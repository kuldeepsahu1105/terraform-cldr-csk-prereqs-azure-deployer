#!/usr/bin/env python3
"""Offline Azure retail estimates and separately scoped Cost Details actuals."""

import argparse
import csv
from datetime import date, datetime, timezone
from decimal import Decimal, Inexact, InvalidOperation, localcontext
import hashlib
import io
import json
import os
from pathlib import Path
import re
import sys


class InputError(ValueError):
    """An input cannot be interpreted without guessing."""


def require(condition, message):
    if not condition:
        raise InputError(message)


def fields(obj, required, optional=()):
    require(isinstance(obj, dict), "Expected an object")
    require(set(required) <= obj.keys(), f"Missing fields: {set(required) - obj.keys()}")
    require(obj.keys() <= set(required) | set(optional),
            f"Unexpected fields: {obj.keys() - set(required) - set(optional)}")


def text(value):
    require(isinstance(value, str) and bool(value.strip()), "Expected nonempty string")
    require(not any(ord(c) < 32 for c in value), "Control characters are not allowed")
    return value


def number(value, signed=False):
    require(isinstance(value, (str, int, Decimal)) and not isinstance(value, bool),
            "Use decimal strings or JSON numbers")
    try:
        result = Decimal(value)
    except (InvalidOperation, TypeError, ValueError) as exc:
        raise InputError(f"Invalid decimal: {value!r}") from exc
    require(result.is_finite() and (signed or result >= 0), f"Invalid amount: {value}")
    require(len(result.as_tuple().digits) <= 28 and abs(result.as_tuple().exponent) <= 12,
            "Decimal exceeds supported precision (28 digits, 12 decimal places)")
    return result


def timestamp(value):
    parsed = datetime.fromisoformat(text(value).replace("Z", "+00:00"))
    require(parsed.tzinfo is not None, "Timestamp must include timezone")
    return parsed.astimezone(timezone.utc)


def period(value):
    fields(value, ("start", "end"))
    require(all(re.fullmatch(r"\d{4}-\d{2}-\d{2}", text(value[k])) for k in ("start", "end")),
            "Period dates must be YYYY-MM-DD")
    start, end = date.fromisoformat(text(value["start"])), date.fromisoformat(text(value["end"]))
    require(start < end, "Period end must be after start (end is exclusive)")
    return start, end


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, f"Duplicate JSON key: {key}")
        result[key] = value
    return result


def read_json(path):
    return json.loads(Path(path).read_text(encoding="utf-8"),
                      parse_float=Decimal, object_pairs_hook=unique_object)


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def serializable(value):
    if isinstance(value, Decimal):
        return format(value, "f")
    if isinstance(value, dict):
        return {k: serializable(v) for k, v in value.items()}
    if isinstance(value, list):
        return [serializable(v) for v in value]
    return value


# Quantities are per resource, not per subnet attachment. Units are deliberately
# closed: an unfamiliar Azure unit must be reviewed rather than guessed.
UNITS = {
    "1 Hour": ("hours", Decimal(1)),
    "1 GB": ("GB", Decimal(1)),
    "1 GB/Month": ("GB-month", Decimal(1)),
    "1 GiB/Month": ("GiB-month", Decimal(1)),
    "1/Month": ("resource-month", Decimal(1)),
    "1 Month": ("resource-month", Decimal(1)),
    "10K": ("operations", Decimal(10000)),
    "1M": ("queries", Decimal(1000000)),
    "1": ("operations", Decimal(1)),
}
COMPONENTS = {
    "azurerm_nat_gateway": {"gateway": "hours", "processed_data": "GB"},
    "azurerm_bastion_host": {"host": "hours", "outbound_data": "GB"},
    "azurerm_public_ip": {"address": "hours"},
    "azurerm_linux_virtual_machine": {"compute": "hours", "os_disk": "resource-month"},
    "azurerm_managed_disk": {"disk": "resource-month"},
    "azurerm_storage_account": {
        "blob_capacity": "GB-month", "operations": "operations", "egress": "GB",
    },
    "azurerm_storage_share": {"file_capacity": "GB-month", "operations": "operations"},
    "azurerm_dns_zone": {"zone": "resource-month", "queries": "queries"},
    "azurerm_private_dns_zone": {"zone": "resource-month", "queries": "queries"},
}
NO_METER = {
    "azurerm_resource_group", "azurerm_virtual_network", "azurerm_subnet",
    "azurerm_network_security_group", "azurerm_network_interface",
    "azurerm_subnet_network_security_group_association",
    "azurerm_subnet_nat_gateway_association", "azurerm_nat_gateway_public_ip_association",
    "azurerm_private_dns_zone_virtual_network_link", "azurerm_dns_ns_record",
    "azurerm_storage_container", "azurerm_role_assignment",
}
RELATIONSHIPS = {
    "azurerm_subnet_network_security_group_association",
    "azurerm_subnet_nat_gateway_association",
    "azurerm_nat_gateway_public_ip_association",
}
SELECTOR = (
    "meterId", "meterName", "productName", "skuName", "armSkuName",
    "serviceName", "armRegionName", "unitOfMeasure",
)
EXCLUSIONS = [
    "Not an invoice or full subscription total; taxes, prepaid credits, support, "
    "Marketplace, commitments/discounts and resources outside supplied inventory excluded.",
    "Retail model excludes unmodeled bandwidth, storage tiers/transactions, disk "
    "transactions, snapshots, backup, monitoring and downstream CSK/CCF/AWC workloads.",
    "Existing/shared resources not in managed Terraform inventory are excluded; "
    "shared managed resources are counted once in full, without cost allocation.",
]


def inventory(document):
    require(isinstance(document, dict) and "format_version" in document,
            "Expected terraform show -json plan or state")
    require(text(document["format_version"]).split(".")[0] == "1",
            "Unsupported Terraform JSON format version")
    planned = "planned_values" in document
    root = document.get("planned_values" if planned else "values")
    require(isinstance(root, dict), "Missing planned_values/values")
    resources, addresses, ids = [], set(), set()

    def walk(module):
        require(isinstance(module, dict), "Invalid Terraform module")
        require(isinstance(module.get("resources", []), list), "Invalid resource list")
        for item in module.get("resources", []):
            require(isinstance(item, dict), "Invalid resource")
            kind = text(item.get("type"))
            require(item.get("mode") in ("managed", "data"), "Invalid Terraform resource mode")
            if item.get("mode") != "managed" or not kind.startswith("azurerm_"):
                continue
            address = text(item.get("address"))
            require(address not in addresses, f"Duplicate resource address: {address}")
            addresses.add(address)
            values = item.get("values") or {}
            require(isinstance(values, dict), f"Invalid values: {address}")
            for key in ("location", "size"):
                if values.get(key) is not None:
                    text(values[key])
            tags = values.get("tags") or {}
            require(isinstance(tags, dict), f"Invalid resource tags: {address}")
            if tags.get("NodeRole") is not None:
                text(tags["NodeRole"])
            resource_id = values.get("id")
            if resource_id:
                resource_id = text(resource_id).lower().rstrip("/")
                require(re.match(r"^/subscriptions/[^/]+/resourcegroups/[^/]+/", resource_id)
                        or item["type"] in NO_METER, f"Invalid ARM resource ID: {address}")
                if kind not in RELATIONSHIPS:
                    require(resource_id not in ids, f"Duplicate/shared ARM ID: {resource_id}")
                    ids.add(resource_id)
            require(planned or resource_id, f"State resource missing ID: {address}")
            attributes = {
                key: values[key] for key in (
                    "size", "sku", "sku_name", "account_tier", "account_replication_type",
                    "account_kind", "access_tier", "quota", "os_disk",
                    "storage_account_type", "disk_size_gb", "storage_account_id",
                    "source_image_reference", "disk_iops_read_write", "disk_mbps_read_write",
                    "tier",
                ) if key in values
            }
            # os_disk can contain provider-computed IDs, but never copy the VM's
            # authentication/image/custom_data or the storage account's keys.
            if "os_disk" in attributes:
                require(isinstance(attributes["os_disk"], (list, type(None))),
                        f"Invalid os_disk: {address}")
                require(all(isinstance(disk, dict) for disk in attributes["os_disk"] or []),
                        f"Invalid disk values: {address}")
                attributes["os_disk"] = [
                    {k: disk[k] for k in ("disk_size_gb", "storage_account_type") if k in disk}
                    for disk in attributes["os_disk"] or []
                ]
            resources.append({
                "address": address, "type": item["type"], "id": resource_id,
                "provider": "azure", "resource_id": resource_id,
                "billing_resource_id": resource_id if kind not in RELATIONSHIPS else None,
                "subscription_id": resource_id.split("/")[2] if resource_id and
                resource_id.startswith("/subscriptions/") else None,
                "provenance": "terraform_show_json:planned_values" if planned
                else "terraform_show_json:values",
                "region": values.get("location"), "attributes": attributes,
                "node_role": tags.get("NodeRole")
                or ("admin" if address.startswith(
                    "module.admin.azurerm_linux_virtual_machine.admin[") else None),
            })
        require(isinstance(module.get("child_modules", []), list), "Invalid child module list")
        for child in module.get("child_modules", []):
            walk(child)

    walk(root.get("root_module", {}))
    require(resources, "Inventory contains no managed Azure resources")
    by_id = {r["id"]: r for r in resources if r["id"] and r["type"] not in RELATIONSHIPS}
    for resource in resources:
        parent_id = resource["attributes"].get("storage_account_id")
        if resource["type"] == "azurerm_storage_share" and isinstance(parent_id, str):
            parent = by_id.get(parent_id.lower().rstrip("/"))
            if parent is not None:
                resource["region"] = parent["region"]
                resource["attributes"]["parent_storage"] = {
                    key: parent["attributes"].get(key)
                    for key in ("account_tier", "account_replication_type")
                }
    return sorted(resources, key=lambda r: r["address"]), "planned" if planned else "deployed"


def load_config(config):
    fields(config, ("schema_version", "currency", "period", "hours", "inventory_as_of",
                    "bindings"), ("price_source", "actuals", "sku_source"))
    require(type(config["schema_version"]) is int and config["schema_version"] == 1,
            "Unsupported config schema_version")
    require(re.fullmatch(r"[A-Z]{3}", text(config["currency"])), "Invalid currency")
    start, end = period(config["period"])
    hours = number(config["hours"])
    require(hours <= Decimal((end - start).days * 24), "Hours exceed estimate period")
    timestamp(config["inventory_as_of"])
    require(isinstance(config["bindings"], dict), "bindings must be an object")
    return hours


def load_prices(document, source, as_of):
    fields(source, ("source", "retrieved_at"))
    text(source["source"])
    retrieved = timestamp(source["retrieved_at"])
    require(retrieved <= as_of, "Price retrieval is after report generation")
    require(isinstance(document, dict) and isinstance(document.get("Items"), list),
            "Retail export must contain Items")
    require(not document.get("NextPageLink"), "Incomplete retail export: follow NextPageLink first")
    seen = set()
    for rate in document["Items"]:
        require(isinstance(rate, dict), "Invalid Retail Items record")
        require(all(key in rate for key in (*SELECTOR, "currencyCode", "type",
                                            "retailPrice", "tierMinimumUnits",
                                            "effectiveStartDate", "isPrimaryMeterRegion")),
                "Retail record missing required provider fields")
        for key in (*SELECTOR, "currencyCode", "type", "effectiveStartDate"):
            require(isinstance(rate[key], str), f"Invalid Retail field: {key}")
        require(type(rate["isPrimaryMeterRegion"]) is bool, "Invalid primary meter flag")
        key = tuple(str(rate[k]) for k in (*SELECTOR, "currencyCode", "type",
                                          "tierMinimumUnits", "effectiveStartDate"))
        require(key not in seen, "Duplicate retail rate/version")
        seen.add(key)
        number(rate["retailPrice"])
        number(rate["tierMinimumUnits"])
        require(timestamp(rate["effectiveStartDate"]) <= retrieved,
                "Retail export contains future-effective rate")
    return document["Items"]


def validate_meter(resource, component, selector):
    kind, attrs = resource["type"], resource["attributes"]
    service = {
        "azurerm_nat_gateway": "NAT Gateway",
        "azurerm_public_ip": "Virtual Network",
        "azurerm_bastion_host": "Azure Bastion",
        "azurerm_storage_account": "Bandwidth" if component == "egress" else "Storage",
        "azurerm_storage_share": "Storage",
        "azurerm_managed_disk": "Storage",
        "azurerm_dns_zone": "Azure DNS",
        "azurerm_private_dns_zone": "Azure DNS",
        "azurerm_linux_virtual_machine": "Virtual Machines" if component == "compute" else "Storage",
    }[kind]
    require(selector["serviceName"] == service, "Meter service does not match resource")
    label = " ".join(selector[k] for k in ("productName", "skuName", "meterName")).lower()
    if kind == "azurerm_nat_gateway":
        require(selector["productName"] == "NAT Gateway"
                and selector["skuName"] == "Standard" and attrs.get("sku_name") == "Standard",
                "Only matching Standard NAT Gateway meters supported")
    if kind == "azurerm_bastion_host":
        if attrs.get("sku") is None:
            return "Bastion SKU unknown in inventory"
        require(str(attrs.get("sku", "")).lower() in label and attrs.get("sku"),
                "Bastion SKU mismatch/unknown")
    if kind == "azurerm_public_ip":
        if attrs.get("sku") is None:
            return "Public IP SKU unknown in inventory"
        require(selector["productName"] == "IP Addresses"
                and selector["meterName"] == "Standard IPv4 Static Public IP"
                and attrs.get("sku") == "Standard",
                "Public IP SKU mismatch/unknown")
    if kind == "azurerm_linux_virtual_machine" and component == "compute":
        if attrs.get("size") is None:
            return "VM SKU unknown in inventory"
        require(selector["armSkuName"] == attrs.get("size"), "VM SKU does not match inventory")
        require(not any(word in label for word in (
            "windows", "spot", "low priority", "red hat", "rhel", "suse", "ubuntu pro")),
                "Linux on-demand VM cannot use Windows/Spot meter")
        images = attrs.get("source_image_reference")
        if not images:
            return "VM image unknown; cannot verify unlicensed Ubuntu compute meter"
        require(isinstance(images, list) and len(images) == 1 and isinstance(images[0], dict),
                "Invalid VM image reference")
        require(images[0].get("publisher") == "Canonical" and
                str(images[0].get("offer", "")).startswith("ubuntu-"),
                "Only this deployer's Canonical Ubuntu image is supported")
    if kind == "azurerm_storage_account":
        if attrs.get("account_tier") is None or attrs.get("account_replication_type") is None:
            return "Storage tier/replication unknown in inventory"
        require(attrs.get("account_tier") == "Standard"
                and attrs.get("account_replication_type") == "ZRS"
                and (component == "egress" or "zrs" in label),
                "Only inventory-matched Standard ZRS storage supported")
        if component == "blob_capacity":
            tier = attrs.get("access_tier")
            require(tier and tier.lower() in label and "blob" in label,
                    "Blob access tier mismatch/unknown")
        if component == "operations":
            require("blob" in label, "Account operations must be Blob-only, excluding Files")
    if kind == "azurerm_storage_share":
        require("files" in label, "Azure Files capacity requires Files meter")
        parent = attrs.get("parent_storage")
        if parent is None:
            return "Files parent storage configuration unknown"
        require(parent.get("account_tier") == "Standard"
                and parent.get("account_replication_type") == "ZRS" and "zrs" in label,
                "Files replication/tier does not match parent storage")
    if kind in ("azurerm_dns_zone", "azurerm_private_dns_zone"):
        visibility = "Private" if kind == "azurerm_private_dns_zone" else "Public"
        require(selector["skuName"] == visibility,
                "Public/private DNS meter does not match zone")
        require(selector["meterName"] == f"{visibility} {'Zone' if component == 'zone' else 'Queries'}",
                "DNS meter does not match component")
    if component in ("os_disk", "disk"):
        disks = attrs.get("os_disk") if component == "os_disk" else [attrs]
        if not disks:
            return "Disk configuration unavailable"
        require(len(disks) == 1, "Ambiguous disk configuration")
        disk = disks[0]
        require(disk.get("storage_account_type") == "Premium_LRS" and
                "premium" in label and "lrs" in label, "Only Premium LRS disk meters supported")
        size = disk.get("disk_size_gb")
        # Azure Premium SSD v1 provisioned-size tiers. No image default assumed.
        tiers = [(4, "P1"), (8, "P2"), (16, "P3"), (32, "P4"), (64, "P6"),
                 (128, "P10"), (256, "P15"), (512, "P20"), (1024, "P30"),
                 (2048, "P40"), (4096, "P50"), (8192, "P60"), (16384, "P70"),
                 (32767, "P80")]
        if size is None:
            return "Disk provisioned size unknown; cannot select a Premium LRS tier"
        size = number(size)
        require(size > 0, "Disk size must be positive")
        tier = next((name for limit, name in tiers if size <= limit), None)
        if component == "disk" and attrs.get("tier") is not None:
            tier = text(attrs["tier"])
            require(tier in {name for _, name in tiers}, "Unsupported disk performance tier")
            require(next(limit for limit, name in tiers if name == tier) >= size,
                    "Disk performance tier is below provisioned capacity")
        require(tier is not None and selector["meterName"] == f"{tier} LRS Disk",
                "Disk meter tier does not match provisioned size")
    return None


def estimate(resources, config, rates):
    hours = load_config(config)
    known = {f'{r["address"]}::{component}'
             for r in resources if r["type"] not in NO_METER
             for component in COMPONENTS.get(r["type"], {"unmodeled": None})}
    require(config["bindings"].keys() <= known,
            f"Bindings not in inventory: {config['bindings'].keys() - known}")
    rows = []
    for resource in resources:
        if resource["type"] in NO_METER:
            continue
        components = COMPONENTS.get(resource["type"], {"unmodeled": None})
        for component, expected_unit in components.items():
            key = f'{resource["address"]}::{component}'
            row = {
                "key": key, "resource": resource["address"], "component": component,
                "status": "unavailable", "reason": "Missing exact meter binding/usage",
                "quantity": hours if expected_unit == "hours" else None,
                "quantity_unit": expected_unit, "assumption": "One resource; configured active hours"
                if expected_unit == "hours" else None,
                "rate": None, "amount": None, "currency": config["currency"],
                "meter": None, "requested_meter": None, "region_reason": None,
            }
            binding = config["bindings"].get(key)
            if binding is not None:
                fields(binding, ("selector", "assumption"), ("usage", "region_reason"))
                fields(binding["selector"], SELECTOR)
                selector = binding["selector"]
                for value in selector.values():
                    require(isinstance(value, str), f"{key}: selector values must be strings")
                row["assumption"] = text(binding["assumption"])
                row["requested_meter"] = selector
                row["region_reason"] = binding.get("region_reason")
                require(expected_unit is not None, f"{key}: unsupported resource type")
                unit = UNITS.get(selector["unitOfMeasure"])
                require(unit is not None and unit[0] == expected_unit,
                        f"{key}: incompatible/unsupported meter unit")
                if expected_unit == "hours":
                    require("usage" not in binding, f"{key}: hours come from config.hours")
                else:
                    fields(binding.get("usage"), ("quantity", "unit"))
                    require(binding["usage"]["unit"] == expected_unit,
                            f"{key}: usage unit mismatch")
                    row["quantity"] = number(binding["usage"]["quantity"])
                region = resource["region"]
                if region is None and resource["type"] in {"azurerm_dns_zone",
                                                           "azurerm_private_dns_zone"}:
                    region = "global"
                if region is None:
                    row["reason"] = "Resource region unknown in Terraform JSON"
                    rows.append(row)
                    continue
                if selector["armRegionName"] != region:
                    require(selector["armRegionName"] in ("", "global", "Global"),
                            f"{key}: rate region does not match resource region")
                    text(binding.get("region_reason"))
                unavailable = validate_meter(resource, component, selector)
                matches = [rate for rate in rates
                           if all(rate[k] == selector[k] for k in SELECTOR)
                           and rate["currencyCode"] == config["currency"]
                           and rate["type"] == "Consumption"
                           and rate["isPrimaryMeterRegion"] is True
                           and timestamp(rate["effectiveStartDate"]).date()
                           <= date.fromisoformat(config["period"]["start"])]
                if unavailable:
                    row["reason"] = unavailable
                elif matches:
                    # A single flat, dated rate only. Tiering and changing rates
                    # require another model, not choosing an arbitrary first row.
                    require(len(matches) == 1, f"{key}: ambiguous/tiered/versioned rate")
                    rate = matches[0]
                    require(number(rate["tierMinimumUnits"]) == 0,
                            f"{key}: nonzero tier is unsupported")
                    changes = [r for r in rates
                               if all(r[k] == selector[k] for k in SELECTOR)
                               and r["currencyCode"] == config["currency"]
                               and r["type"] == "Consumption"
                               and date.fromisoformat(config["period"]["start"])
                               < timestamp(r["effectiveStartDate"]).date()
                               < date.fromisoformat(config["period"]["end"])]
                    require(not changes, f"{key}: rate changes within period")
                    row.update(status="priced", reason=None, rate=number(rate["retailPrice"]),
                               meter={k: rate[k] for k in (*SELECTOR, "type", "currencyCode",
                                                         "effectiveStartDate",
                                                         "isPrimaryMeterRegion", "tierMinimumUnits")},
                               amount=row["quantity"] / unit[1] * number(rate["retailPrice"]))
                else:
                    row["reason"] = "No eligible primary Consumption rate for exact selector/currency/date"
            rows.append(row)
    subtotal = sum((row["amount"] for row in rows if row["amount"] is not None), Decimal(0))
    priced = sum(row["status"] == "priced" for row in rows)
    return {
        "label": "PROVIDER-PRICED ESTIMATE", "period": config["period"],
        "currency": config["currency"], "hours": hours, "rows": rows,
        "priced_subtotal": subtotal if priced else None,
        "total": None, "status": "incomplete" if priced else "unavailable",
        "priced_components": priced, "required_components": len(rows),
    }


def enrich_specs(resources, skus, source, generated_at):
    if skus is not None:
        fields(source, ("source", "retrieved_at"))
        text(source["source"])
        require(timestamp(source["retrieved_at"]) <= generated_at, "Future SKU retrieval timestamp")
        if isinstance(skus, dict):
            require(not skus.get("nextLink"), "Incomplete Resource SKUs export: follow nextLink")
            skus = skus.get("value")
        require(isinstance(skus, list), "Azure Resource SKUs export must be an array or value envelope")
    indexed = {}
    for sku in skus or []:
        require(isinstance(sku, dict), "Invalid Azure Resource SKUs record")
        if sku.get("resourceType") != "virtualMachines":
            continue
        name = text(sku.get("name"))
        require(isinstance(sku.get("locations"), list), "SKU locations must be an array")
        require(isinstance(sku.get("capabilities"), list), "SKU capabilities must be an array")
        capabilities = {}
        for cap in sku["capabilities"]:
            require(isinstance(cap, dict), "Invalid SKU capability")
            key = text(cap.get("name"))
            require(key not in capabilities, f"Duplicate SKU capability: {key}")
            capabilities[key] = cap.get("value")
        for region in sku["locations"]:
            key = (name, text(region))
            require(key not in indexed, f"Duplicate SKU/location: {key}")
            indexed[key] = capabilities
    for resource in resources:
        attrs = resource["attributes"]
        vm = resource["type"] == "azurerm_linux_virtual_machine"
        caps = indexed.get((attrs.get("size"), resource["region"]), {}) if vm else {}
        cpu = caps.get("vCPUsAvailable", caps.get("vCPUs"))
        ram = caps.get("MemoryGB")
        cpu, ram = number(cpu) if cpu is not None else None, number(ram) if ram is not None else None
        require(cpu is None or cpu > 0 and cpu == cpu.to_integral_value(), "Invalid vCPU count")
        require(ram is None or ram > 0, "Invalid MemoryGB")
        disks = attrs.get("os_disk", []) if vm else (
            [attrs] if resource["type"] == "azurerm_managed_disk" else [])
        resource["specifications"] = {
            "resource_count": 1,
            "physical_count": 0 if resource["type"] in RELATIONSHIPS else (
                1 if resource["type"] in COMPONENTS or resource["type"] in NO_METER else None),
            "node_count": 1 if vm else None,
            "node_role": resource.get("node_role") if vm else None,
            "node_type": attrs.get("size") if vm else None,
            "vcpu": cpu, "memory_gb": ram,
            "capability_source": source if caps else None,
            "disks": [{
                "role": "os" if vm else "managed",
                "count": 1, "type": disk.get("storage_account_type"),
                "size_gb": disk.get("disk_size_gb"),
                "iops": disk.get("disk_iops_read_write"),
                "throughput_mb_per_second": disk.get("disk_mbps_read_write"),
                "performance_tier": disk.get("tier"),
            } for disk in disks or []],
        }


def add_breakdowns(resources, estimates):
    breakdown = []
    groups = {}
    for resource in resources:
        specs = resource["specifications"]
        rows = [row for row in estimates["rows"] if row["resource"] == resource["address"]]
        priced = [row["amount"] for row in rows if row["amount"] is not None]
        compute = next((row for row in rows if row["component"] == "compute"), None)
        item = {
            "resource": resource["address"], "resource_type": resource["type"],
            "region": resource["region"], **specs,
            "active_hours": estimates["hours"] if any(
                row["quantity_unit"] == "hours" for row in rows) else None,
            "compute_hourly_rate": compute["rate"] if compute else None,
            "compute_period_cost": compute["amount"] if compute else None,
            "priced_subtotal": sum(priced, Decimal(0)) if priced else None,
            "total": None, "meter_keys": [row["key"] for row in rows],
            "currency": estimates["currency"],
        }
        breakdown.append(item)
        key = (resource["type"], specs["node_role"], specs["node_type"], resource["region"])
        groups.setdefault(key, []).append(item)

    def common(items, field):
        values = [item[field] for item in items]
        return values[0] if values and values[0] is not None and all(
            value == values[0] for value in values) else None

    rollups = []
    for (kind, role, node_type, region), items in groups.items():
        compute = [item["compute_period_cost"] for item in items]
        priced = [item["priced_subtotal"] for item in items if item["priced_subtotal"] is not None]
        rollups.append({
            "resource_type": kind, "node_role": role, "node_type": node_type,
            "region": region, "resource_count": len(items),
            "physical_count": sum(item["physical_count"] for item in items) if all(
                item["physical_count"] is not None for item in items) else None,
            "node_count": len(items) if kind == "azurerm_linux_virtual_machine" else None,
            "vcpu_per_node": common(items, "vcpu"), "memory_gb_per_node": common(items, "memory_gb"),
            "active_hours": common(items, "active_hours"),
            "compute_hourly_rate": common(items, "compute_hourly_rate"),
            "compute_per_node_period": common(items, "compute_period_cost"),
            "compute_group_period": sum(compute, Decimal(0)) if all(
                amount is not None for amount in compute) else None,
            "priced_subtotal": sum(priced, Decimal(0)) if priced else None,
            "total": None, "currency": estimates["currency"],
            "resources": [item["resource"] for item in items],
            "disk_count": sum(disk["count"] for item in items for disk in item["disks"]),
        })
    estimates["resource_breakdown"], estimates["type_rollups"] = breakdown, rollups


def add_actual_rollups(resources, billed):
    groups = {}
    scope = billed["scope"]["resource_ids"] if billed["scope"] else []
    for resource in resources:
        if resource["billing_resource_id"] not in scope:
            continue
        key = (resource["type"], resource["node_role"],
               resource["specifications"]["node_type"], resource["region"])
        groups.setdefault(key, []).append(resource)
    rollups = []
    for (kind, role, node_type, region), items in groups.items():
        ids = {item["id"] for item in items}
        rows = [row for row in billed["rows"] if row["resource"] in ids]
        subtotal = sum((row["amount"] for row in rows), Decimal(0)) if rows else None
        rollups.append({
            "resource_type": kind, "node_role": role, "node_type": node_type, "region": region,
            "physical_count": len(items), "matched_resources": len({row["resource"] for row in rows}),
            "billing_records": len(rows), "subtotal": subtotal,
            "total": subtotal if billed["status"] == "finalized" else None,
            "currency": billed["currency"], "period": billed["period"],
        })
    billed["type_rollups"] = rollups


def billing_date(value):
    if re.fullmatch(r"\d{1,2}/\d{1,2}/\d{4}", value):
        return datetime.strptime(value, "%m/%d/%Y").date()
    require(re.fullmatch(r"\d{4}-\d{2}-\d{2}", value), "Unsupported billing date format")
    return date.fromisoformat(value)


def actuals(path, manifest, resources, currency, generated_at):
    if path is None:
        require(manifest is None, "actuals manifest supplied without --billing-csv")
        return {"label": "BILLED / COST MANAGEMENT ACTUALS", "status": "unavailable",
                "reason": "No billing export supplied", "rows": [], "subtotal": None,
                "total": None, "currency": currency, "source": None,
                "period": None, "metric": None, "scope": None, "freshness": None,
                "excluded_rows": None, "no_records_resource_ids": []}
    fields(manifest, ("source", "exported_at", "data_through", "period", "metric",
                      "subscription_id", "tags", "finalized", "complete"))
    text(manifest["source"])
    start, end = period(manifest["period"])
    exported, through = timestamp(manifest["exported_at"]), timestamp(manifest["data_through"])
    require(through <= exported <= generated_at, "Invalid billing freshness timestamps")
    require(manifest["metric"] == "ActualCost",
            "Only ActualCost Cost Details accepted; amortized costs are not billed costs")
    require(type(manifest["finalized"]) is bool and type(manifest["complete"]) is bool,
            "finalized/complete must be booleans")
    require(isinstance(manifest["tags"], dict), "Actuals tags must be an object")
    for key, value in manifest["tags"].items():
        text(key)
        text(value)
    subscription = text(manifest["subscription_id"]).lower()
    scope_ids = {r["billing_resource_id"] for r in resources if r["billing_resource_id"] and
                 r["billing_resource_id"].startswith(f"/subscriptions/{subscription}/")}
    require(scope_ids, "Billing scope has no inventory ARM IDs in this subscription")
    rows, seen, skipped = [], set(), 0
    with Path(path).open(encoding="utf-8-sig", newline="") as handle:
        reader = csv.DictReader(handle)
        required = {"Date", "SubscriptionId", "ResourceId", "CostInBillingCurrency",
                    "BillingCurrencyCode", "ChargeType", "Tags"}
        require(reader.fieldnames is not None and required <= set(reader.fieldnames),
                f"Cost Details CSV requires columns: {sorted(required)}")
        require(len(reader.fieldnames) == len(set(reader.fieldnames)), "Duplicate CSV headers")
        for index, record in enumerate(reader, 2):
            require(None not in record and None not in record.values(), f"Malformed CSV row {index}")
            day = billing_date(record["Date"])
            amount = number(record["CostInBillingCurrency"], signed=True)
            require(record["BillingCurrencyCode"] == currency,
                    f"Billing row {index}: mixed/mismatched currency")
            require(record["ChargeType"] in ("Usage", "Purchase", "Refund", "Credit"),
                    f"Billing row {index}: unknown ChargeType")
            require(start <= day < end, f"Billing row {index}: outside declared period")
            require(day <= through.date(), f"Billing row {index}: after data_through")
            tags = json.loads(record["Tags"] or "{}", object_pairs_hook=unique_object)
            require(isinstance(tags, dict), f"Billing row {index}: invalid Tags")
            resource_id = record["ResourceId"].lower().rstrip("/")
            canonical = {
                **record, "Date": day, "ResourceId": resource_id,
                "SubscriptionId": record["SubscriptionId"].lower(),
                "CostInBillingCurrency": amount, "Tags": json.dumps(tags, sort_keys=True),
            }
            signature = tuple(canonical.values())
            require(signature not in seen, f"Duplicate billing row {index}; reconcile overlapping exports")
            seen.add(signature)
            if (record["SubscriptionId"].lower() != subscription or resource_id not in scope_ids
                    or any(tags.get(k) != v for k, v in manifest["tags"].items())):
                skipped += 1
                continue
            rows.append({
                "key": f"billing:{index}", "resource": resource_id,
                "component": record["ChargeType"], "status": "reported",
                "reason": None, "amount": amount, "currency": currency,
                "date": day.isoformat(), "invoice_id": record.get("InvoiceId") or None,
            })
    complete = (manifest["complete"] and manifest["finalized"]
                and through.date() >= end and bool(rows))
    return {
        "label": "BILLED / COST MANAGEMENT ACTUALS",
        "status": ("finalized" if complete else "partial") if rows else "unavailable",
        "reason": ("No matching billing records; not evidence of zero spend. " if not rows else "")
                  + "CostInBillingCurrency is before prepaid credits and taxes; "
                    "open-period ActualCost is provisional, not an invoice.",
        "source": {**manifest, "sha256": digest(path)},
        "period": manifest["period"], "metric": manifest["metric"],
        "freshness": {"exported_at": manifest["exported_at"], "data_through": manifest["data_through"]},
        "scope": {"subscription_id": subscription, "resource_ids": sorted(scope_ids),
                  "tags": manifest["tags"]},
        "currency": currency, "rows": rows, "excluded_rows": skipped,
        "no_records_resource_ids": sorted(scope_ids - {row["resource"] for row in rows}),
        "subtotal": sum((r["amount"] for r in rows), Decimal(0)) if rows else None,
        "total": sum((r["amount"] for r in rows), Decimal(0)) if complete else None,
    }


def build_report(terraform_path, config_path, prices_path=None, billing_path=None, sku_path=None):
    config = read_json(config_path)
    load_config(config)
    generated = datetime.now(timezone.utc)
    require(timestamp(config["inventory_as_of"]) <= generated, "Inventory timestamp is in the future")
    resources, kind = inventory(read_json(terraform_path))
    require(bool(sku_path) == ("sku_source" in config),
            "--sku-inventory and config.sku_source must be supplied together")
    enrich_specs(resources, read_json(sku_path) if sku_path else None,
                 config.get("sku_source"), generated)
    require(bool(prices_path) == ("price_source" in config),
            "--prices and config.price_source must be supplied together")
    rates = load_prices(read_json(prices_path), config["price_source"], generated) if prices_path else []
    with localcontext() as context:
        context.prec = 128
        context.traps[Inexact] = True
        estimates = estimate(resources, config, rates)
        add_breakdowns(resources, estimates)
        billed = actuals(billing_path, config.get("actuals"), resources, config["currency"], generated)
        add_actual_rollups(resources, billed)
    warnings = list(EXCLUSIONS)
    if rates:
        warnings.append("Offline retail snapshot, not a live quote; no price validity end is provided. "
                        "Rates are held constant across the estimate period.")
    if config["currency"] != "USD":
        warnings.append("Azure Retail non-USD prices are reference estimates, not USD retail quotes.")
    if kind == "planned":
        warnings.append("Planned inventory is the desired post-plan snapshot, not deployment evidence. "
                        "Destroy/replacement transition costs and deferred/unknown instances are excluded.")
    if not rates:
        warnings.append("No provider retail export supplied; prices remain unavailable.")
    return serializable({
        "schema_version": 1,
        "metadata": {
            "provider": "azure", "cloud": "commercial", "generated_at": generated.isoformat(),
            "inventory_kind": kind, "inventory_as_of": config["inventory_as_of"],
            "inventory_sha256": digest(terraform_path), "config_sha256": digest(config_path),
            "price_source": {**config["price_source"], "sha256": digest(prices_path)}
            if prices_path else None,
            "estimate_period": config["period"], "currency": config["currency"],
            "sku_source": {**config["sku_source"], "sha256": digest(sku_path)} if sku_path else None,
            "allocation": "full cost once per managed ARM resource",
            "money_encoding": "unrounded decimal strings; null means unavailable",
        },
        "resources": resources, "estimates": estimates, "actuals": billed,
        "coverage": {
            "managed_resources": len(resources),
            "resources_without_direct_meter": [r["address"] for r in resources if r["type"] in NO_METER],
            "unpriced_components": [r["key"] for r in estimates["rows"] if r["status"] != "priced"],
            "exclusions": EXCLUSIONS,
        },
        "warnings": warnings,
    })


def tabular_rows(report):
    # Both tabular formats include every canonical metadata field as a JSON
    # pointer/value row, alongside a human-friendly common ledger.
    for category in ("estimates", "actuals"):
        for row in report[category]["rows"]:
            yield [category, row["key"], row["resource"], row["component"], row["status"],
                   row.get("quantity"), row.get("quantity_unit"), row.get("rate"),
                   row["amount"], row["currency"], row.get("reason"),
                   *([""] * len(DETAILS)), ""]
    for category, key in (("estimates", "priced_subtotal"), ("estimates", "total"),
                          ("actuals", "subtotal"), ("actuals", "total")):
        yield [category, key, "", "", report[category]["status"], "", "", "",
               report[category][key], report[category]["currency"], "",
               *([""] * len(DETAILS)), ""]
    for category, items in (("resource_breakdown", report["estimates"]["resource_breakdown"]),
                            ("type_rollup", report["estimates"]["type_rollups"]),
                            ("actual_type_rollup", report["actuals"]["type_rollups"])):
        for index, item in enumerate(items):
            disk = item["disks"][0] if item.get("disks") else {}
            details = {
                **item, "vcpu": item.get("vcpu", item.get("vcpu_per_node")),
                "memory_gb": item.get("memory_gb", item.get("memory_gb_per_node")),
                "disk_type": disk.get("type"), "disk_gb": disk.get("size_gb"),
                "disk_iops": disk.get("iops"),
                "disk_throughput_mb_per_second": disk.get("throughput_mb_per_second"),
            }
            yield [category, str(index), item.get("resource", ""), item["resource_type"],
                   report["actuals"]["status"] if category == "actual_type_rollup" else "incomplete",
                   "", "", "", item.get("priced_subtotal", item.get("subtotal")), item["currency"], "",
                   *(details.get(key) for key in DETAILS), ""]

    def flatten(value, pointer=""):
        if isinstance(value, dict) and value:
            for key, child in value.items():
                escaped = str(key).replace("~", "~0").replace("/", "~1")
                yield from flatten(child, pointer + "/" + escaped)
        elif isinstance(value, list) and value:
            for index, child in enumerate(value):
                yield from flatten(child, pointer + "/" + str(index))
        else:
            yield ["metadata", pointer, "", "", "", "", "", "", "", "", "",
                   *([""] * len(DETAILS)),
                   json.dumps(value, ensure_ascii=True)]

    yield from flatten(report)


DETAILS = ["node_role", "node_type", "resource_count", "physical_count", "node_count", "vcpu", "memory_gb",
           "active_hours", "compute_hourly_rate", "compute_period_cost",
           "compute_per_node_period", "compute_group_period", "disk_type", "disk_gb",
           "disk_iops", "disk_throughput_mb_per_second", "disk_count"]
HEADER = ["category", "key", "resource", "component", "status", "quantity",
          "quantity_unit", "rate", "amount", "currency", "reason", *DETAILS, "value"]


def write_reports(report, prefix):
    prefix = Path(prefix)
    require(prefix.name not in ("", ".", ".."), "Invalid output prefix")
    prefix.parent.mkdir(parents=True, exist_ok=True)
    rows = [[("" if v is None else str(v)) for v in row] for row in tabular_rows(report)]
    buffer = io.StringIO(newline="")
    writer = csv.writer(buffer)
    writer.writerow(HEADER)
    writer.writerows(rows)

    def table(data):
        widths = [max(len(row[i]) for row in data) for i in range(len(data[0]))]
        return "\n".join(" | ".join(value.ljust(widths[i]) for i, value in enumerate(row))
                         .rstrip() for row in data)

    ledger = table([HEADER[:11], *(row[:11] for row in rows if row[0] in ("estimates", "actuals"))])
    detail_columns = ["category", "resource", "component", *DETAILS, "amount", "currency"]
    detail_indices = [HEADER.index(key) for key in detail_columns]
    detail_table = table([detail_columns, *(
        [row[i] for i in detail_indices] for row in rows
        if row[0] in ("resource_breakdown", "type_rollup", "actual_type_rollup"))])
    metadata = table([["JSON pointer", "Value"],
                      *([row[1], row[-1]] for row in rows if row[0] == "metadata")])
    contents = {
        ".json": json.dumps(report, indent=2, ensure_ascii=True) + "\n",
        ".csv": buffer.getvalue(),
        ".txt": "Azure infrastructure costs - ESTIMATES and ACTUALS ARE SEPARATE\n"
                "Blank amount = unavailable. Subtotals are NOT full infrastructure totals.\n\n"
                + ledger + "\n\nPHYSICAL INVENTORY / TYPE ROLLUPS (not additional charges)\n"
                + detail_table + "\n\n" + metadata + "\n",
    }
    for suffix, content in contents.items():
        path = Path(str(prefix) + suffix)
        # Refuse symlinks and keep billing/inventory artifacts private, including
        # existing outputs created under a more permissive umask.
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as handle:
            os.fchmod(handle.fileno(), 0o600)
            handle.write(content)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--terraform-json", required=True, type=Path)
    parser.add_argument("--config", required=True, type=Path)
    parser.add_argument("--prices", type=Path)
    parser.add_argument("--billing-csv", type=Path)
    parser.add_argument("--sku-inventory", type=Path)
    parser.add_argument("--output-prefix", required=True, type=Path)
    args = parser.parse_args(argv)
    try:
        inputs = [p.resolve() for p in (args.terraform_json, args.config, args.prices,
                                       args.billing_csv, args.sku_inventory) if p is not None]
        outputs = [Path(str(args.output_prefix) + suffix).resolve()
                   for suffix in (".txt", ".csv", ".json")]
        require(not set(inputs) & set(outputs), "Output would overwrite an input")
        report = build_report(args.terraform_json, args.config, args.prices,
                              args.billing_csv, args.sku_inventory)
        write_reports(report, args.output_prefix)
    except Inexact:
        print("cost-report: Decimal precision exceeded; refusing rounded costs", file=sys.stderr)
        return 2
    except (InputError, OSError, ValueError, csv.Error) as exc:
        print(f"cost-report: {exc}", file=sys.stderr)
        return 2
    print(f"Wrote {args.output_prefix}.{{txt,json,csv}} (offline; partial coverage)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
