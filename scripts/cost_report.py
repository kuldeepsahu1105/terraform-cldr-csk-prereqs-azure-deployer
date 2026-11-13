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
                      "assumption": "VM runs continuously for the entire period",
                      "price": price, "amount_exact": str(raw) if raw is not None else None,
                      "amount": str(raw.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)) if raw is not None else None,
                      "reason": None if price else "Missing binding or unsupported/unknown VM image or region."})
    priced = [Decimal(line["amount"]) for line in lines if line["amount"] is not None]
    subtotal = str(sum(priced, Decimal(0))) if priced else None
    return {"schema_version": 1,
            "metadata": {"generated_at": datetime.now(timezone.utc).isoformat(), "inventory_kind": inventory_kind,
                         "region_declaration": config["region"], "period": config["period"],
                         "currency": config["currency"], "input_sha256": hashes},
            "resources": inventory, "estimates": {"lines": lines, "priced_subtotal": subtotal,
                                                   "complete_total": None},
            "actuals": actuals(billing),
            "warnings": ["Priced subtotal is incomplete, not a quote or total; excludes disks, networking, "
                         "storage, DNS, Bastion, traffic, taxes and other charges.",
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
                     "amount": line["amount"], "currency": report["metadata"]["currency"],
                     "detail": json.dumps(line["price"]) if line["price"] else line["reason"]})
        text.append(f"VM compute: {line['address']} = {line['amount'] or 'unknown'} "
                    f"{report['metadata']['currency']} ({line['quantity_hours']} hours)")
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
                                                "quantity_hours", "amount", "currency", "detail"])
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
