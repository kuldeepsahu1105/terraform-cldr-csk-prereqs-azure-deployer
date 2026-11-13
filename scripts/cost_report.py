#!/usr/bin/env python3
"""Generate an offline Azure cost report from saved provider evidence."""

import argparse
import csv
import hashlib
import io
import json
import os
import re
import sys
import tempfile
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
from pathlib import Path


class ReportError(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise ReportError(message)


def amount(value, label, signed=False):
    require(value is not None and not isinstance(value, bool), f"{label}: number required")
    try:
        number = Decimal(str(value))
    except InvalidOperation as exc:
        raise ReportError(f"{label}: invalid number") from exc
    require(number.is_finite() and (signed or number >= 0), f"{label}: invalid number")
    return number


def timestamp(value):
    require(isinstance(value, str), "timestamp must be a string")
    try:
        result = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError as exc:
        raise ReportError(f"invalid timestamp: {value}") from exc
    require(result.tzinfo is not None, "timestamp must include a timezone")
    return result.astimezone(timezone.utc)


def interval(value):
    start, end = timestamp(value["start"]), timestamp(value["end"])
    require(start < end, "period start must precede exclusive end")
    return start, end


def read(path):
    data = Path(path).read_bytes()

    def unique(pairs):
        result = {}
        for key, value in pairs:
            require(key not in result, f"duplicate JSON key: {key}")
            result[key] = value
        return result

    return json.loads(data, parse_float=Decimal, object_pairs_hook=unique), hashlib.sha256(data).hexdigest()


def resources(document):
    require(isinstance(document.get("format_version"), str)
            and re.fullmatch(r"1\.\d+", document["format_version"]), "Terraform show JSON 1.x required")
    require(not document.get("errored") and document.get("complete") is not False
            and not document.get("deferred_changes"), "incomplete or errored Terraform plan")
    planned = "planned_values" in document
    root = document.get("planned_values" if planned else "values", {}).get("root_module")
    require(isinstance(root, dict), "Terraform root_module missing")
    result, addresses, identities = [], set(), set()

    def walk(module):
        for item in module.get("resources", []):
            if item.get("mode") != "managed" or not item.get("type", "").startswith("azurerm_"):
                continue
            require(item.get("provider_name") == "registry.terraform.io/hashicorp/azurerm",
                    "unverified Azure provider")
            address, values = item["address"], item.get("values")
            require(isinstance(values, dict) and address not in addresses, "invalid or duplicate resource")
            addresses.add(address)
            identity = values.get("id")
            if identity:
                require(isinstance(identity, str) and identity.lower() not in identities,
                        "duplicate or invalid Azure resource ID")
                identities.add(identity.lower())
            result.append({"address": address, "type": item["type"], "id": identity, "values": values})
        for child in module.get("child_modules", []):
            walk(child)

    walk(root)
    require(result, "no managed Azure resources in inventory")
    return result, "planned" if planned else "deployed"


def price_catalog(document, config, start, end):
    require(document.get("schema_version") == 1 and document.get("source") == "azure-retail-prices",
            "unsupported pricing envelope")
    collected = timestamp(document["collected_at"])
    require(collected <= datetime.now(timezone.utc), "pricing collection is in the future")
    response = document["response"]
    require(not response.get("NextPageLink") and isinstance(response.get("Items"), list),
            "pricing response missing Items or has unconsumed pagination")
    bindings = config.get("vm_price_bindings", {})
    require(isinstance(bindings, dict), "vm_price_bindings must be an object")
    catalog = {}
    for size, binding in bindings.items():
        require(isinstance(size, str) and isinstance(binding, dict)
                and isinstance(binding.get("meterId"), str) and isinstance(binding.get("skuId"), str),
                "invalid VM price binding")
        matches = [p for p in response["Items"] if p.get("meterId") == binding["meterId"]
                   and p.get("skuId") == binding["skuId"] and p.get("armRegionName") == config["region"]
                   and p.get("currencyCode") == config["currency"] and p.get("type") == "Consumption"]
        require(matches, f"{size}: bound price missing")
        for p in matches:
            name = p.get("productName", "")
            meter = p.get("meterName", "")
            sku = p.get("skuName", "")
            require(p.get("serviceName") == "Virtual Machines" and p.get("armSkuName") == size
                    and p.get("unitOfMeasure") == "1 Hour" and type(p.get("isPrimaryMeterRegion")) is bool
                    and re.fullmatch(r"Virtual Machines .+ Series", name) is not None
                    and not re.search(r"windows|spot|low priority|promo", f"{name} {meter} {sku}", re.I)
                    and not p.get("reservationTerm") and amount(p.get("tierMinimumUnits"), "tier minimum") == 0,
                    f"{size}: bound price is not a Linux on-demand hourly VM meter")
        dated = sorted(((timestamp(p["effectiveStartDate"]), p) for p in matches), key=lambda pair: pair[0])
        require(len({date for date, _ in dated}) == len(dated), f"{size}: ambiguous prices")
        selection_time = min(start, collected)
        prior = [(date, p) for date, p in dated if date <= selection_time]
        require(prior and not any(selection_time < date < min(end, collected) for date, _ in dated),
                f"{size}: missing applicable price or price changes during observed period")
        effective, item = prior[-1]
        rate = amount(item["retailPrice"], "retail price")
        catalog[size] = {"source": document["source"], "collected_at": document["collected_at"],
                         "effective_at": effective.isoformat(), "region": config["region"],
                         "currency": config["currency"], "meter_id": item["meterId"],
                         "sku_id": item["skuId"], "product_name": item["productName"],
                         "meter_name": item["meterName"], "unit": item["unitOfMeasure"],
                         "is_primary_meter_region": item["isPrimaryMeterRegion"],
                         "rate": str(rate)}
    return catalog


DISK_CAPACITY = {
    "P1": 4, "P2": 8, "P3": 16, "P4": 32, "P6": 64, "P10": 128,
    "P15": 256, "P20": 512, "P30": 1024, "P40": 2048, "P50": 4096,
    "P60": 8192, "P70": 16384, "P80": 32767,
}

# Exact Retail Prices product/sku/meter/unit/region, not fuzzy SKU matching.
METERS = {
    "nat_hours": ("NAT Gateway", "NAT Gateway", "Standard", "Standard Gateway", "1 Hour", "Global"),
    "nat_data": ("NAT Gateway", "NAT Gateway", "Standard", "Standard Data Processed", "1 GB", "Global"),
    "public_ip_hours": ("Virtual Network", "IP Addresses", "Standard", "Standard IPv4 Static Public IP", "1 Hour", "regional"),
    "bastion_hours": ("Azure Bastion", "Azure Bastion", "Basic", "Basic Gateway", "1 Hour", "regional"),
    "blob_capacity": ("Storage", "General Block Blob v2", "Hot ZRS", "Hot ZRS Data Stored", "1 GB/Month", "regional"),
    "file_capacity": ("Storage", "Files v2", "Standard ZRS", "ZRS Data Stored", "1 GB/Month", "regional"),
    "public_dns_zone": ("Azure DNS", "Azure DNS", "Public", "Public Zone", "1", ""),
    "private_dns_zone": ("Azure DNS", "Azure DNS", "Private", "Private Zone", "1", ""),
    "public_dns_queries": ("Azure DNS", "Azure DNS", "Public", "Public Queries", "1M", ""),
    "private_dns_queries": ("Azure DNS", "Azure DNS", "Private", "Private Queries", "1M", ""),
}
KNOWN_TIERED_METERS = {"blob_capacity", "public_dns_zone", "private_dns_zone", "public_dns_queries"}
for disk_tier in DISK_CAPACITY:
    METERS[f"premium_disk:{disk_tier}"] = (
        "Storage", "Premium SSD Managed Disks", f"{disk_tier} LRS",
        f"{disk_tier} LRS Disk", "1/Month", "regional")


def additional_prices(document, config, start, end):
    bindings = config.get("price_bindings", {})
    require(isinstance(bindings, dict), "price_bindings must be an object")
    collected = timestamp(document["collected_at"])
    result = {}
    for key, binding in bindings.items():
        require(key in METERS, f"unsupported price binding: {key}")
        require(isinstance(binding, dict) and isinstance(binding.get("meterId"), str)
                and isinstance(binding.get("skuId"), str), f"{key}: invalid price binding")
        service, product, sku, meter, unit, region = METERS[key]
        region = config["region"] if region == "regional" else region
        matches = [p for p in document["response"]["Items"]
                   if p.get("meterId") == binding["meterId"] and p.get("skuId") == binding["skuId"]
                   and p.get("armRegionName") == region and p.get("currencyCode") == config["currency"]
                   and p.get("type") == "Consumption"]
        require(matches, f"{key}: bound price missing")
        for item in matches:
            require((item.get("serviceName"), item.get("productName"), item.get("skuName"),
                     item.get("meterName"), item.get("unitOfMeasure")) == (service, product, sku, meter, unit)
                    and not item.get("reservationTerm"), f"{key}: wrong meter attributes")
        dated = [(timestamp(p["effectiveStartDate"]), amount(p["tierMinimumUnits"], "tier minimum"), p)
                 for p in matches]
        require(len({(date, tier) for date, tier, _ in dated}) == len(dated), f"{key}: ambiguous price tier")
        selection = min(start, collected)
        zero = sorted(((date, p) for date, tier, p in dated if tier == 0 and date <= selection),
                      key=lambda pair: pair[0])
        require(zero and not any(selection < date < min(end, collected) for date, _, _ in dated),
                f"{key}: missing applicable price or price changes during observed period")
        effective, item = zero[-1]
        higher = [(tier, date) for date, tier, _ in dated if tier > 0 and date <= min(end, collected)]
        boundary = min(higher) if higher else None
        result[key] = {"source": document["source"], "collected_at": document["collected_at"],
                       "effective_at": effective.isoformat(), "region": region or "global",
                       "currency": config["currency"], "meter_id": item["meterId"], "sku_id": item["skuId"],
                       "product_name": product, "meter_name": meter, "unit": unit,
                       "rate": str(amount(item["retailPrice"], "retail price")),
                       "first_tier_limit": str(boundary[0]) if boundary else None,
                       "tier_effective_at": boundary[1].isoformat() if boundary else None,
                       "tier_schedule_incomplete": key in KNOWN_TIERED_METERS and not higher}
    if "private_dns_queries" in result:
        public = result.get("public_dns_queries")
        limit = public["first_tier_limit"] if public else None
        result["private_dns_queries"]["first_tier_limit"] = limit
        result["private_dns_queries"]["tier_schedule_incomplete"] = limit is None
        result["private_dns_queries"]["tier_reference"] = ({
            "meter_id": public["meter_id"], "sku_id": public["sku_id"],
            "effective_at": public["tier_effective_at"], "collected_at": public["collected_at"]
        } if limit is not None else None)
    return result


def same_region(values, region):
    location = values.get("location")
    return isinstance(location, str) and location.replace(" ", "").lower() == region


def full_month(start, end):
    return (start.day == 1 and start.hour == start.minute == start.second == start.microsecond == 0
            and end.day == 1 and end.hour == end.minute == end.second == end.microsecond == 0
            and (end.year * 12 + end.month) - (start.year * 12 + start.month) == 1)


def extra_lines(items, config, catalog, start, end, hours):
    usage = config.get("usage", {})
    require(isinstance(usage, dict), "usage must be an object")
    addresses = {item["address"] for item in items}
    require(set(usage) <= addresses, "usage contains an unknown resource address")
    accounts = {item["id"].lower(): item for item in items
                if item["type"] == "azurerm_storage_account" and item["id"]}
    disk_ids = {item["id"].lower() for item in items
                if item["type"] == "azurerm_managed_disk" and item["id"]}
    result = []
    monthly_hours = amount(config["monthly_hours"], "monthly_hours") if "monthly_hours" in config else None
    require(monthly_hours is None or monthly_hours > 0, "monthly_hours must be positive")

    def add(item, dimension, key, quantity, eligible, assumption, details, scope_quantity=None, scope_group=None):
        price = catalog.get(key)
        scopes = details.get("tier_scope_usage", {})
        require(isinstance(scopes, dict), "tier_scope_usage must be an object")
        reason = None
        if not eligible:
            reason = "Unsupported or unknown resource attributes."
        elif quantity is None:
            reason = "Missing required usage or monthly-hours assumption."
        elif price is None:
            reason = "Missing price binding."
        elif price["tier_schedule_incomplete"]:
            reason = "Known tiered meter has no higher tier in the export."
        elif price["first_tier_limit"] is not None:
            scope = scopes.get(dimension)
            if scope is None:
                reason = "First-tier scope usage is unknown."
            else:
                scope = amount(scope, "tier scope usage")
                require(scope >= (scope_quantity if scope_quantity is not None else quantity),
                        f"{dimension}: tier scope usage is less than line usage")
                if scope > Decimal(price["first_tier_limit"]):
                    reason = "Tier scope exceeds first-tier boundary."
        raw = quantity * Decimal(price["rate"]) if reason is None else None
        result.append({"address": item["address"], "dimension": dimension,
                       "quantity": str(quantity) if quantity is not None else None,
                       "unit": METERS[key][4] if key in METERS else None,
                       "quantity_hours": str(quantity) if key in METERS and METERS[key][4] == "1 Hour" and quantity is not None else None,
                       "assumption": assumption, "price": price,
                       "tier_scope_usage": str(scopes[dimension]) if dimension in scopes else None,
                       "amount_exact": str(raw) if raw is not None else None,
                       "amount": str(raw.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)) if raw is not None else None,
                       "reason": reason, "_scope_group": scope_group,
                       "_scope_quantity": scope_quantity if scope_quantity is not None else quantity})

    for item in items:
        v, kind, address = item["values"], item["type"], item["address"]
        details = usage.get(address, {})
        require(isinstance(details, dict), f"{address}: usage must be an object")
        allowed = {
            "azurerm_nat_gateway": {"nat_data_gb"},
            "azurerm_storage_account": {"blob_average_gb"},
            "azurerm_storage_share": {"file_average_gb"},
            "azurerm_dns_zone": {"dns_queries"},
            "azurerm_private_dns_zone": {"dns_queries"},
            "azurerm_linux_virtual_machine": {"disk_tier", "disk_default_performance"},
            "azurerm_managed_disk": {"disk_tier", "disk_default_performance"},
        }.get(kind, set()) | {"tier_scope_usage"}
        require(set(details) <= allowed, f"{address}: unsupported usage key")
        require("disk_default_performance" not in details or type(details["disk_default_performance"]) is bool,
                f"{address}: disk_default_performance must be boolean")
        scopes = details.get("tier_scope_usage", {})
        require(isinstance(scopes, dict), f"{address}: tier_scope_usage must be an object")
        allowed_scopes = {
            "azurerm_storage_account": {"blob_capacity"},
            "azurerm_storage_share": {"file_capacity"},
            "azurerm_dns_zone": {"public_dns_zone", "public_dns_queries"},
            "azurerm_private_dns_zone": {"private_dns_zone", "private_dns_queries"},
        }.get(kind, set())
        require(set(scopes) <= allowed_scopes, f"{address}: unsupported tier scope key")
        regional = same_region(v, config["region"])
        if kind == "azurerm_nat_gateway":
            eligible = regional and v.get("sku_name") == "Standard"
            add(item, "nat_hours", "nat_hours", hours, eligible, "Gateway exists for the entire period.", details)
            quantity = amount(details["nat_data_gb"], "NAT data GB") if "nat_data_gb" in details else None
            add(item, "nat_data", "nat_data", quantity, eligible, "Operator-declared GB processed in period.", details)
        elif kind == "azurerm_public_ip":
            eligible = (regional and v.get("sku") == "Standard" and v.get("allocation_method") == "Static"
                        and v.get("ip_version") == "IPv4")
            add(item, "public_ip_hours", "public_ip_hours", hours, eligible,
                "Public IP exists for the entire period.", details)
        elif kind == "azurerm_bastion_host":
            add(item, "bastion_hours", "bastion_hours", hours, regional and v.get("sku") == "Basic",
                "Basic Bastion exists for the entire period; data transfer excluded.", details)
        elif kind == "azurerm_storage_account":
            eligible = (regional and v.get("account_tier") == "Standard" and
                        v.get("account_replication_type") == "ZRS" and v.get("account_kind") == "StorageV2"
                        and v.get("access_tier") == "Hot" and v.get("is_hns_enabled") is False)
            average = amount(details["blob_average_gb"], "blob average GB") if "blob_average_gb" in details else None
            quantity = average * hours / monthly_hours if average is not None and monthly_hours else None
            add(item, "blob_capacity", "blob_capacity", quantity, eligible,
                "Account-wide average hot blob GB, converted with operator monthly_hours.", details,
                average, (item["id"] or address).lower())
        elif kind == "azurerm_storage_share":
            account_id = v.get("storage_account_id")
            account = accounts.get(account_id.lower()) if isinstance(account_id, str) else None
            av = account["values"] if account else {}
            eligible = (account is not None and same_region(av, config["region"]) and
                        av.get("account_tier") == "Standard" and av.get("account_replication_type") == "ZRS"
                        and av.get("account_kind") == "StorageV2" and v.get("access_tier") == "TransactionOptimized")
            average = amount(details["file_average_gb"], "file average GB") if "file_average_gb" in details else None
            quantity = average * hours / monthly_hours if average is not None and monthly_hours else None
            add(item, "file_capacity", "file_capacity", quantity, eligible,
                "Share average stored GB, converted with operator monthly_hours; quota is not usage.", details,
                average, account_id.lower() if isinstance(account_id, str) else address)
        elif kind in ("azurerm_dns_zone", "azurerm_private_dns_zone"):
            zone = "public" if kind == "azurerm_dns_zone" else "private"
            add(item, f"{zone}_dns_zone", f"{zone}_dns_zone", Decimal(1) if full_month(start, end) else None,
                True, "One zone for a complete UTC calendar month; tier scope must be declared.", details,
                scope_group="dns:zones")
            count = amount(details["dns_queries"], "DNS queries") if "dns_queries" in details else None
            add(item, f"{zone}_dns_queries", f"{zone}_dns_queries",
                count / 1000000 if count is not None else None, True,
                "Operator-declared queries for this zone during the period, in millions.", details,
                scope_group="dns:queries")
        if kind in ("azurerm_linux_virtual_machine", "azurerm_managed_disk"):
            os_disks = v.get("os_disk") if kind == "azurerm_linux_virtual_machine" else None
            disk = os_disks[0] if isinstance(os_disks, list) and len(os_disks) == 1 and isinstance(os_disks[0], dict) else {}
            if kind == "azurerm_managed_disk":
                disk = {"disk_size_gb": v.get("disk_size_gb"), "storage_account_type": v.get("storage_account_type")}
            if kind == "azurerm_linux_virtual_machine" and disk.get("managed_disk_id"):
                require(disk["managed_disk_id"].lower() not in disk_ids, "OS disk duplicated as a managed disk")
            tier = details.get("disk_tier")
            require(tier is None or isinstance(tier, str), f"{address}: disk_tier must be a string")
            key = f"premium_disk:{tier}"
            size = disk.get("disk_size_gb")
            capacity = DISK_CAPACITY.get(tier)
            lower = max((value for value in DISK_CAPACITY.values() if capacity and value < capacity), default=0)
            eligible = (regional and disk.get("storage_account_type") == "Premium_LRS"
                        and capacity is not None and isinstance(size, int) and not isinstance(size, bool)
                        and lower < size <= capacity and details.get("disk_default_performance") is True)
            quantity = hours / monthly_hours if monthly_hours else None
            add(item, "premium_disk", key, quantity, eligible,
                "Operator-confirmed P tier and default performance; excludes extra disk charges.", details)
    groups = {}
    for line in result:
        if line["_scope_group"] is not None:
            group_key = line["_scope_group"] if line["_scope_group"].startswith("dns:") else (
                line["dimension"], line["_scope_group"])
            groups.setdefault(group_key, []).append(line)
    for group_key, group in groups.items():
        if not any(line["price"] and line["price"]["first_tier_limit"] is not None for line in group):
            continue
        declared = {amount(line["tier_scope_usage"], "tier scope usage") for line in group
                    if line["tier_scope_usage"] is not None}
        require(len(declared) <= 1, f"{group_key}: inconsistent shared tier scope usage")
        known = sum((line["_scope_quantity"] for line in group if line["_scope_quantity"] is not None), Decimal(0))
        require(not declared or next(iter(declared)) >= known,
                f"{group_key}: tier scope usage is less than combined resource usage")
    for line in result:
        del line["_scope_group"]
        del line["_scope_quantity"]
    return result


def actuals(document):
    if document is None:
        return {"status": "unavailable", "reason": "No Cost Management export supplied.", "subtotal": None}
    require(document.get("schema_version") == 1 and document.get("source") == "azure-cost-management-query",
            "unsupported billing envelope")
    collected = timestamp(document["collected_at"])
    require(collected <= datetime.now(timezone.utc), "billing collection is in the future")
    if document.get("status") == "unavailable":
        require(isinstance(document.get("reason"), str) and document["reason"].strip(), "unavailable reason required")
        return {"status": "unavailable", "reason": document["reason"], "subtotal": None,
                "source": document["source"], "collected_at": document["collected_at"]}
    scope = document["scope"]
    require(isinstance(scope, str) and re.fullmatch(r"/subscriptions/[0-9a-fA-F-]{36}/resourceGroups/[^/]+", scope, re.I),
            "billing scope must be a resource group")
    request = document["request"]
    require(set(request) == {"type", "timeframe", "timePeriod", "dataset"}
            and request.get("type") == "ActualCost" and request.get("timeframe") == "Custom",
            "billing requires Custom ActualCost")
    dataset = request.get("dataset")
    require(dataset == {"aggregation": {"totalCost": {"name": "PreTaxCost", "function": "Sum"}},
                        "granularity": "None"},
            "billing requires unfiltered, ungrouped PreTaxCost sum")
    period = request["timePeriod"]
    start, end = timestamp(period["from"]), timestamp(period["to"])
    require(start <= end <= collected, "billing period must end before collection")
    response = document["response"]["properties"]
    require(not response.get("nextLink"), "billing response has unconsumed pagination")
    columns, rows = response["columns"], response["rows"]
    require(isinstance(columns, list) and isinstance(rows, list), "invalid billing result")
    names = [c["name"] for c in columns]
    require(len(names) == len(set(names)) and set(names) == {"PreTaxCost", "Currency"},
            "unexpected billing columns")
    base = {"source": document["source"], "scope": scope, "request": request,
            "collected_at": document["collected_at"], "subtotal": None}
    if not rows:
        return {**base, "status": "unavailable", "reason": "No billing rows returned; not assumed zero."}
    require(len(rows) == 1 and isinstance(rows[0], list) and len(rows[0]) == len(names),
            "billing result must contain one ungrouped row")
    row = dict(zip(names, rows[0]))
    currency = row["Currency"]
    require(isinstance(currency, str) and re.fullmatch(r"[A-Z]{3}", currency), "invalid billing currency")
    return {**base, "status": "observed", "currency": currency,
            "subtotal": str(amount(row["PreTaxCost"], "actual cost", signed=True)),
            "reason": "Resource-group scope, not inventory attribution; data may be delayed or revised."}


def generate(inv, prices, config, billing, hashes):
    require(config.get("schema_version") == 1, "unsupported config version")
    require(isinstance(config.get("region"), str) and re.fullmatch(r"[a-z0-9]+", config["region"]),
            "region must be an Azure region code")
    require(isinstance(config.get("currency"), str) and re.fullmatch(r"[A-Z]{3}", config["currency"]),
            "currency must be a three-letter uppercase code")
    start, end = interval(config["period"])
    items, inventory_kind = resources(inv)
    catalog = price_catalog(prices, config, start, end)
    extra_catalog = additional_prices(prices, config, start, end)
    seconds = (end - start).days * 86400 + (end - start).seconds
    hours = (Decimal(seconds) + Decimal((end - start).microseconds) / 1000000) / 3600
    lines, inventory = [], []
    for item in items:
        values, kind, address = item["values"], item["type"], item["address"]
        inventory.append({"address": address, "type": kind, "id": item["id"],
                          "location": values.get("location"),
                          "vm_size": values.get("size") if kind == "azurerm_linux_virtual_machine" else None})
        if kind != "azurerm_linux_virtual_machine":
            continue
        size = values.get("size")
        image = values.get("source_image_reference") or []
        location = values.get("location")
        eligible = (isinstance(image, list) and len(image) == 1 and isinstance(image[0], dict) and
                    isinstance(image[0].get("publisher"), str) and
                    image[0]["publisher"].lower() == "canonical" and
                    image[0].get("offer") == "ubuntu-24_04-lts" and image[0].get("sku") == "server"
                    and isinstance(location, str) and location.replace(" ", "").lower() == config["region"])
        price = catalog.get(size) if eligible else None
        raw = hours * Decimal(price["rate"]) if price else None
        lines.append({"address": address, "dimension": "linux_vm_compute", "quantity_hours": str(hours),
                      "quantity": str(hours), "unit": "1 Hour",
                      "assumption": "VM runs continuously for the entire period",
                      "price": price, "amount_exact": str(raw) if raw is not None else None,
                      "amount": str(raw.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)) if raw is not None else None,
                      "reason": None if price else "Missing binding or unsupported/unknown VM image or region."})
    lines.extend(extra_lines(items, config, extra_catalog, start, end, hours))
    priced = [Decimal(line["amount"]) for line in lines if line["amount"] is not None]
    subtotal = str(sum(priced, Decimal(0))) if priced else None
    return {"schema_version": 1,
            "metadata": {"generated_at": datetime.now(timezone.utc).isoformat(), "inventory_kind": inventory_kind,
                         "region_declaration": config["region"], "period": config["period"],
                         "monthly_hours": str(config["monthly_hours"]) if "monthly_hours" in config else None,
                         "currency": config["currency"], "input_sha256": hashes},
            "resources": inventory, "estimates": {"lines": lines, "priced_subtotal": subtotal,
                                                   "complete_total": None},
            "actuals": actuals(billing),
            "warnings": ["Priced subtotal is incomplete, not a quote or total; unsupported dimensions, "
                         "operations, traffic, disk extras, taxes and other charges are excluded.",
                         "Region and export provenance are operator declarations, not independently verified.",
                         "Retail prices are not negotiated prices; historical availability is not guaranteed. "
                         "Rates are projected unchanged beyond their collection time.",
                         "Actuals are resource-group scoped and are not compared with or attributed to inventory."]}


def render(report):
    json_text = json.dumps(report, indent=2, ensure_ascii=True) + "\n"
    text = ["Azure cost report (incomplete)", "", "Inventory: " + report["metadata"]["inventory_kind"],
            "Region (declared): " + report["metadata"]["region_declaration"],
            "Estimate period: " + json.dumps(report["metadata"]["period"]),
            "Estimate currency: " + report["metadata"]["currency"], ""]
    rows = []
    for resource in report["resources"]:
        rows.append({"section": "inventory", "address": resource["address"], "type": resource["type"],
                     "resource_id": resource["id"]})
        text.append(f"Resource: {resource['address']} ({resource['type']})")
    for line in report["estimates"]["lines"]:
        rows.append({"section": "estimate", "address": line["address"], "quantity_hours": line["quantity_hours"],
                     "dimension": line["dimension"], "quantity": line["quantity"], "unit": line["unit"],
                     "amount": line["amount"], "currency": report["metadata"]["currency"],
                     "assumption": line["assumption"], "reason": line["reason"],
                     "tier_scope_usage": line.get("tier_scope_usage"),
                     "detail": json.dumps(line["price"]) if line["price"] else None})
        text.append(f"{line['dimension']}: {line['address']} = {line['amount'] or 'unknown'} "
                    f"{report['metadata']['currency']} ({line['quantity'] or 'unknown'} {line['unit'] or 'unit unknown'})"
                    + (f" - {line['reason']}" if line["reason"] else ""))
    actual = report["actuals"]
    text.extend(["", f"Incomplete priced subtotal: {report['estimates']['priced_subtotal'] or 'unknown'} "
                 f"{report['metadata']['currency']}",
                 f"Actuals: {actual['status']}; {actual.get('subtotal') or 'unknown'} {actual.get('currency', '')}",
                 f"Actuals scope: {actual.get('scope', 'unavailable')}", actual["reason"], "",
                 *report["warnings"], "Full provenance and input hashes are in the JSON report."])
    rows.append({"section": "estimate_subtotal", "amount": report["estimates"]["priced_subtotal"],
                 "currency": report["metadata"]["currency"]})
    rows.append({"section": "actual", "amount": actual.get("subtotal"), "currency": actual.get("currency"),
                 "detail": json.dumps(actual)})
    csv_file = io.StringIO(newline="")
    writer = csv.DictWriter(csv_file, fieldnames=["section", "address", "type", "resource_id",
                                                "dimension", "quantity", "unit", "quantity_hours",
                                                "amount", "currency", "assumption", "reason",
                                                "tier_scope_usage", "detail"])
    writer.writeheader()
    writer.writerows(rows)
    return {".json": json_text, ".txt": "\n".join(text) + "\n", ".csv": csv_file.getvalue()}


def write_reports(base, rendered, inputs):
    paths = [Path(str(base) + suffix) for suffix in rendered]
    require(not any(path.resolve() in inputs for path in paths), "output would overwrite an input")
    for path, content in zip(paths, rendered.values()):
        fd, temporary = tempfile.mkstemp(prefix=".cost-report-", dir=path.parent)
        try:
            with os.fdopen(fd, "w", encoding="utf-8", newline="") as output:
                output.write(content)
            os.replace(temporary, path)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for option in ("inventory", "prices", "config", "output"):
        parser.add_argument("--" + option, required=True)
    parser.add_argument("--billing")
    args = parser.parse_args()
    try:
        docs, hashes, paths = {}, {}, set()
        for name in ("inventory", "prices", "config", "billing"):
            path = getattr(args, name)
            if path:
                docs[name], hashes[name] = read(path)
                paths.add(Path(path).resolve())
        report = generate(docs["inventory"], docs["prices"], docs["config"], docs.get("billing"), hashes)
        write_reports(args.output, render(report), paths)
    except (ReportError, OSError, ValueError, KeyError, TypeError, ArithmeticError) as exc:
        print(f"cost report error: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
