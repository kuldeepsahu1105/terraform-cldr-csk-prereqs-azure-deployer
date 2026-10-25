import copy
import csv
from datetime import datetime, timezone
from decimal import Decimal
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "tests/fixtures/costs"
SPEC = importlib.util.spec_from_file_location("cost_report", ROOT / "scripts/cost_report.py")
cost = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(cost)
VM = "module.admin.azurerm_linux_virtual_machine.admin[0]"


class CostReportTests(unittest.TestCase):
    def setUp(self):
        self.config = cost.read_json(FIXTURES / "config.json")
        self.document = cost.read_json(FIXTURES / "terraform-show.json")
        self.resources, _ = cost.inventory(self.document)
        self.rates = cost.read_json(FIXTURES / "retail-recorded.json")["Items"]
        self.now = datetime(2026, 10, 26, tzinfo=timezone.utc)
        self.manifest = {
            "source": "SYNTHETIC Cost Details test data, NOT an Azure account export",
            "exported_at": "2026-10-02T00:00:00Z",
            "data_through": "2026-10-01T00:00:00Z",
            "period": {"start": "2026-09-01", "end": "2026-10-01"},
            "metric": "ActualCost", "subscription_id": "11111111-1111-1111-1111-111111111111",
            "tags": {"Prefix": "example"}, "complete": True, "finalized": True,
        }

    def estimate(self):
        return cost.estimate(self.resources, self.config, self.rates)

    def billed(self, path=None):
        return cost.actuals(path or FIXTURES / "billing-synthetic.csv", self.manifest,
                            self.resources, "USD", self.now)

    def test_recorded_linux_rate_decimal_and_missing_disk(self):
        result = self.estimate()
        self.assertEqual(result["priced_subtotal"], Decimal("30.9504"))
        self.assertEqual(result["rows"][0]["quantity"], Decimal(744))
        self.assertEqual(result["rows"][0]["rate"], Decimal(".0416"))
        self.assertEqual(result["rows"][1]["amount"], None)
        self.assertEqual(result["status"], "incomplete")
        self.assertIsNone(result["total"])

    def test_each_actual_resource_counted_no_subnet_multiplier(self):
        second = copy.deepcopy(self.resources[0])
        second["address"] = VM.replace("[0]", "[1]")
        second["id"] = None
        self.resources.append(second)
        self.config["bindings"][f'{second["address"]}::compute'] = copy.deepcopy(
            self.config["bindings"][f"{VM}::compute"])
        self.assertEqual(self.estimate()["priced_subtotal"], Decimal("61.9008"))
        self.resources.append({"address": "nat-attachment", "type":
                               "azurerm_subnet_nat_gateway_association"})
        self.assertEqual(self.estimate()["priced_subtotal"], Decimal("61.9008"))

    def test_no_rates_or_bindings_never_unknown_zero(self):
        self.rates = []
        result = self.estimate()
        self.assertIsNone(result["priced_subtotal"])
        self.assertIsNone(result["rows"][0]["amount"])
        self.config["bindings"] = {}
        self.assertIsNone(self.estimate()["priced_subtotal"])
        unavailable = cost.actuals(None, None, self.resources, "USD", self.now)
        self.assertEqual(unavailable["status"], "unavailable")
        self.assertIsNone(unavailable["subtotal"])

    def test_explicit_zero_usage_is_not_missing(self):
        self.config["hours"] = "0"
        self.assertEqual(self.estimate()["priced_subtotal"], Decimal(0))
        self.assertEqual(self.estimate()["priced_components"], 1)

    def test_windows_and_spot_rejected(self):
        binding = self.config["bindings"][f"{VM}::compute"]
        for label in ("Windows", "Spot", "Low Priority"):
            with self.subTest(label=label):
                binding["selector"]["productName"] = label
                with self.assertRaises(cost.InputError):
                    self.estimate()

    def test_reservation_devtest_nonprimary_currency_not_consumption(self):
        for field, value in (("type", "Reservation"), ("type", "DevTestConsumption"),
                             ("isPrimaryMeterRegion", False), ("currencyCode", "EUR")):
            with self.subTest(field=field, value=value):
                original = self.rates[0][field]
                self.rates[0][field] = value
                self.assertIsNone(self.estimate()["priced_subtotal"])
                self.rates[0][field] = original

    def test_region_sku_service_unit_and_unknown_binding_rejected(self):
        for field, value in (("armRegionName", "westus"), ("armSkuName", "Standard_B4ms"),
                             ("serviceName", "Storage"), ("unitOfMeasure", "1 GB")):
            with self.subTest(field=field):
                original = self.config["bindings"][f"{VM}::compute"]["selector"][field]
                self.config["bindings"][f"{VM}::compute"]["selector"][field] = value
                with self.assertRaises(cost.InputError):
                    self.estimate()
                self.config["bindings"][f"{VM}::compute"]["selector"][field] = original
        self.config["bindings"]["typo::compute"] = {}
        with self.assertRaises(cost.InputError):
            self.estimate()

    def test_tiers_versions_and_period_price_changes_rejected(self):
        self.rates[0]["tierMinimumUnits"] = 10
        with self.assertRaises(cost.InputError):
            self.estimate()
        self.rates[0]["tierMinimumUnits"] = 0
        for effective in ("2025-09-01T00:00:00Z", "2026-10-10T00:00:00Z"):
            extra = {**self.rates[0], "effectiveStartDate": effective}
            self.rates.append(extra)
            with self.assertRaises(cost.InputError):
                self.estimate()
            self.rates.pop()

    def test_retail_source_pagination_duplicates_future(self):
        document = {"Items": self.rates, "NextPageLink": "https://prices.azure.com/next"}
        with self.assertRaises(cost.InputError):
            cost.load_prices(document, self.config["price_source"], self.now)
        document["NextPageLink"] = None
        document["Items"].append(copy.deepcopy(self.rates[0]))
        with self.assertRaises(cost.InputError):
            cost.load_prices(document, self.config["price_source"], self.now)
        document["Items"].pop()
        document["Items"][0]["effectiveStartDate"] = "2027-01-01T00:00:00Z"
        with self.assertRaises(cost.InputError):
            cost.load_prices(document, self.config["price_source"], self.now)

    def synthetic_meter(self, kind, component, unit, usage_unit, quantity, attributes=None,
                        label="Standard ZRS Hot Blob", region="eastus"):
        self.resources = [{
            "address": "fixture", "type": kind, "region": region,
            "attributes": attributes or {}, "id": None,
        }]
        selector = {key: "" for key in cost.SELECTOR}
        selector.update(meterId="synthetic-meter", meterName=label, productName=label,
                        skuName=label, serviceName="Storage", armRegionName=region,
                        unitOfMeasure=unit)
        binding = {"selector": selector, "usage": {"quantity": quantity, "unit": usage_unit},
                   "assumption": "SYNTHETIC unit semantics fixture; not a provider price"}
        self.config["bindings"] = {f"fixture::{component}": binding}
        self.rates = [{**selector, "currencyCode": "USD", "type": "Consumption",
                       "retailPrice": Decimal("0.25"), "tierMinimumUnits": 0,
                       "isPrimaryMeterRegion": True, "effectiveStartDate": "2025-01-01T00:00:00Z"}]

    def test_azure_10k_operations_and_gb_month_semantics(self):
        attrs = {"account_tier": "Standard", "account_replication_type": "ZRS",
                 "access_tier": "Hot"}
        for component, unit, usage, quantity, expected in (
                ("operations", "10K", "operations", "25000", ".625"),
                ("blob_capacity", "1 GB/Month", "GB-month", "100.5", "25.125")):
            with self.subTest(component=component):
                self.synthetic_meter("azurerm_storage_account", component, unit,
                                     usage, quantity, attrs)
                self.assertEqual(self.estimate()["priced_subtotal"], Decimal(expected))
        self.config["bindings"]["fixture::blob_capacity"]["usage"]["unit"] = "GiB-month"
        with self.assertRaises(cost.InputError):
            self.estimate()

    def test_dns_million_queries_and_global_region(self):
        self.synthetic_meter("azurerm_private_dns_zone", "queries", "1M", "queries",
                             "2500000", label="Private DNS", region="global")
        self.resources[0]["region"] = None
        self.rates[0]["serviceName"] = "Azure DNS"
        self.rates[0]["skuName"] = "Private"
        self.rates[0]["meterName"] = "Private Queries"
        self.config["bindings"]["fixture::queries"]["selector"]["serviceName"] = "Azure DNS"
        self.config["bindings"]["fixture::queries"]["selector"]["skuName"] = "Private"
        self.config["bindings"]["fixture::queries"]["selector"]["meterName"] = "Private Queries"
        self.assertEqual(self.estimate()["priced_subtotal"], Decimal(".625"))

    def test_recorded_nat_global_hour_and_gb_no_shared_subnet_charge(self):
        self.resources = [{
            "address": "nat", "type": "azurerm_nat_gateway", "region": "eastus",
            "attributes": {"sku_name": "Standard"}, "id": None,
        }]
        self.rates = cost.read_json(FIXTURES / "retail-nat-recorded.json")["Items"]
        self.config["bindings"] = {}
        for component, index in (("gateway", 0), ("processed_data", 2)):
            binding = {
                "selector": {k: self.rates[index][k] for k in cost.SELECTOR},
                "assumption": "One Standard NAT gateway; 10 GB processed in report period",
                "region_reason": "Provider primary Global Standard NAT meter for Commercial Cloud",
            }
            if component == "processed_data":
                binding["usage"] = {"quantity": "10", "unit": "GB"}
            self.config["bindings"][f"nat::{component}"] = binding
        self.assertEqual(self.estimate()["priced_subtotal"], Decimal("33.930"))
        self.resources.extend([
            {"address": f"association-{i}", "type": "azurerm_subnet_nat_gateway_association"}
            for i in range(3)
        ])
        self.assertEqual(self.estimate()["priced_subtotal"], Decimal("33.930"))
        del self.config["bindings"]["nat::gateway"]["region_reason"]
        with self.assertRaises(cost.InputError):
            self.estimate()
        self.config["bindings"]["nat::gateway"]["selector"]["armRegionName"] = "US Gov"
        with self.assertRaises(cost.InputError):
            self.estimate()

    def test_disk_months_tier_and_unknown_size(self):
        attrs = {"os_disk": [{"storage_account_type": "Premium_LRS", "disk_size_gb": 32}]}
        self.synthetic_meter("azurerm_linux_virtual_machine", "os_disk", "1/Month",
                             "resource-month", ".5", attrs, label="Premium SSD P4 LRS")
        self.config["bindings"]["fixture::os_disk"]["selector"]["meterName"] = "P4 LRS Disk"
        self.rates[0]["meterName"] = "P4 LRS Disk"
        self.assertEqual(self.estimate()["priced_subtotal"], Decimal(".125"))
        attrs["os_disk"][0]["disk_size_gb"] = None
        self.assertIsNone(self.estimate()["priced_subtotal"])
        attrs["os_disk"][0]["disk_size_gb"] = 64
        with self.assertRaises(cost.InputError):
            self.estimate()

    def test_managed_disk_observed_performance_tier_is_used(self):
        attrs = {"storage_account_type": "Premium_LRS", "disk_size_gb": 32, "tier": "P6"}
        self.synthetic_meter("azurerm_managed_disk", "disk", "1/Month",
                             "resource-month", ".5", attrs, label="Premium SSD P6 LRS")
        self.config["bindings"]["fixture::disk"]["selector"]["meterName"] = "P6 LRS Disk"
        self.rates[0]["meterName"] = "P6 LRS Disk"
        self.assertEqual(self.estimate()["priced_subtotal"], Decimal(".125"))
        attrs["tier"] = "P1"
        with self.assertRaises(cost.InputError):
            self.estimate()

    def test_extreme_magnitudes_do_not_lose_small_costs(self):
        self.rates[0]["retailPrice"] = "9999999999999999999999999999E+12"
        disk = {
            **self.rates[0], "meterId": "synthetic-disk", "meterName": "P4 LRS Disk",
            "productName": "Premium SSD Managed Disks", "skuName": "P4 LRS",
            "armSkuName": "", "serviceName": "Storage", "unitOfMeasure": "1/Month",
            "retailPrice": "0.000000000001",
        }
        self.config["bindings"][f"{VM}::os_disk"] = {
            "selector": {k: disk[k] for k in cost.SELECTOR},
            "usage": {"quantity": "0.000000000001", "unit": "resource-month"},
            "assumption": "Synthetic extreme precision fixture",
        }
        self.document["planned_values"]["root_module"]["child_modules"][0][
            "resources"][0]["values"]["os_disk"][0]["disk_size_gb"] = 32
        with tempfile.TemporaryDirectory() as tmp:
            paths = [Path(tmp) / name for name in ("inventory.json", "config.json", "prices.json")]
            for path, document in zip(paths, (
                    self.document, self.config, {"Items": [self.rates[0], disk]})):
                path.write_text(json.dumps(cost.serializable(document)))
            report = cost.build_report(*paths)
            self.assertTrue(report["estimates"]["priced_subtotal"].endswith(
                ".000000000000000000000001"))
            self.assertEqual(report["estimates"]["type_rollups"][0]["priced_subtotal"],
                             report["estimates"]["priced_subtotal"])

    def test_duplicate_resources_fail_including_case_insensitive_shared_id(self):
        items = self.document["planned_values"]["root_module"]["child_modules"][0]["resources"]
        items.append(copy.deepcopy(items[0]))
        with self.assertRaises(cost.InputError):
            cost.inventory(self.document)
        items[1]["address"] = "shared-alias"
        items[1]["values"]["id"] = items[0]["values"]["id"].upper()
        with self.assertRaises(cost.InputError):
            cost.inventory(self.document)

    def test_association_alias_ids_not_extra_physical_or_billing_resources(self):
        items = self.document["planned_values"]["root_module"]["child_modules"][0]["resources"]
        subnet = copy.deepcopy(items[0])
        subnet.update(address="subnet", type="azurerm_subnet")
        subnet["values"]["id"] = subnet["values"]["id"].replace(
            "Microsoft.Compute/virtualMachines/example", "Microsoft.Network/virtualNetworks/v/subnets/s")
        association = copy.deepcopy(subnet)
        association.update(address="association", type="azurerm_subnet_nat_gateway_association")
        items.extend([subnet, association])
        resources, _ = cost.inventory(self.document)
        self.assertEqual(len(resources), 3)
        attached = next(r for r in resources if r["address"] == "association")
        self.assertEqual(attached["resource_id"], subnet["values"]["id"].lower())
        self.assertIsNone(attached["billing_resource_id"])
        cost.enrich_specs(resources, None, None, self.now)
        self.assertEqual(attached["specifications"]["physical_count"], 0)
        self.assertEqual(attached["specifications"]["resource_count"], 1)
        billed = cost.actuals(FIXTURES / "billing-synthetic.csv", self.manifest,
                             resources, "USD", self.now)
        cost.add_actual_rollups(resources, billed)
        self.assertEqual(sum(item["subtotal"] for item in billed["type_rollups"]
                             if item["subtotal"] is not None), billed["subtotal"])
        self.assertFalse(any(item["resource_type"] == association["type"]
                             for item in billed["type_rollups"]))

    def test_state_inventory_and_secret_allowlist(self):
        self.document["values"] = self.document.pop("planned_values")
        values = self.document["values"]["root_module"]["child_modules"][0]["resources"][0]["values"]
        values["admin_password"] = "SYNTHETIC-MUST-NOT-BE-REPORTED"
        resources, kind = cost.inventory(self.document)
        self.assertEqual(kind, "deployed")
        self.assertNotIn(values["admin_password"], json.dumps(resources))
        self.assertEqual(resources[0]["subscription_id"], self.manifest["subscription_id"])

    def test_actuals_refunds_scopes_period_currency_and_no_estimate_sum(self):
        result = self.billed()
        self.assertEqual(result["subtotal"], Decimal(".20"))
        self.assertEqual(result["total"], Decimal(".20"))
        self.assertEqual(result["excluded_rows"], 1)
        self.assertEqual(result["source"]["period"]["start"], "2026-09-01")
        self.assertNotEqual(result["source"]["period"], self.config["period"])
        self.assertEqual(len(result["rows"]), 2)
        for field, value in (("metric", "AmortizedCost"), ("subscription_id", "wrong"),
                             ("exported_at", "2026-09-01T00:00:00Z")):
            original = self.manifest[field]
            self.manifest[field] = value
            with self.assertRaises(cost.InputError):
                self.billed()
            self.manifest[field] = original

    def test_open_incomplete_and_no_matching_billing_never_final_total(self):
        for field in ("complete", "finalized"):
            self.manifest[field] = False
            self.assertIsNone(self.billed()["total"])
            self.manifest[field] = True
        self.manifest["tags"] = {"Prefix": "not-present"}
        self.assertIsNone(self.billed()["subtotal"])
        self.assertIsNone(self.billed()["total"])
        self.assertEqual(self.billed()["excluded_rows"], 3)

    def test_billing_duplicates_overlap_currency_period_charge_and_tags_errors(self):
        with (FIXTURES / "billing-synthetic.csv").open(newline="") as handle:
            reader = csv.DictReader(handle)
            header, rows = reader.fieldnames, list(reader)
        mutations = [
            rows + [rows[0]],
            rows + [{**rows[0], "Date": "9/1/2026", "CostInBillingCurrency": ".300",
                     "ResourceId": rows[0]["ResourceId"].upper()}],
            [{**rows[0], "BillingCurrencyCode": "EUR"}],
            [{**rows[0], "Date": "2026-10-01"}],
            [{**rows[0], "ChargeType": "Unknown"}],
            [{**rows[0], "Tags": "[]"}],
            [{**rows[0], "CostInBillingCurrency": "NaN"}],
        ]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "billing.csv"
            for mutation in mutations:
                with path.open("w", newline="") as handle:
                    writer = csv.DictWriter(handle, fieldnames=header)
                    writer.writeheader()
                    writer.writerows(mutation)
                with self.assertRaises((cost.InputError, ValueError)):
                    self.billed(path)

    def test_credit_rows_and_partial_watermark_are_not_invoice_total(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "billing.csv"
            original = (FIXTURES / "billing-synthetic.csv").read_text()
            path.write_text(original.replace("Refund", "Credit"))
            self.assertEqual(self.billed(path)["subtotal"], Decimal(".20"))
            self.manifest["data_through"] = "2026-09-30T00:00:00Z"
            self.assertIsNone(self.billed(path)["total"])
            self.assertEqual(self.billed(path)["status"], "partial")

    def test_missing_known_sku_region_and_unsupported_resources_remain_visible(self):
        self.resources[0]["region"] = None
        result = self.estimate()
        self.assertIsNone(result["priced_subtotal"])
        self.assertIn("region unknown", result["rows"][0]["reason"])
        self.resources[0]["region"] = "eastus"
        size = self.resources[0]["attributes"].pop("size")
        self.assertIn("VM SKU unknown", self.estimate()["rows"][0]["reason"])
        self.resources[0]["attributes"]["size"] = size
        self.resources[0]["attributes"]["source_image_reference"] = None
        self.assertIn("VM image unknown", self.estimate()["rows"][0]["reason"])
        self.resources.append({"address": "future-resource", "type": "azurerm_future_service",
                               "attributes": {}, "region": "eastus", "id": None})
        self.assertEqual(self.estimate()["rows"][-1]["component"], "unmodeled")

    def test_config_on_nonmeter_resource_is_not_silently_ignored(self):
        self.resources.append({"address": "association", "type": "azurerm_subnet_nat_gateway_association"})
        self.config["bindings"]["association::unmodeled"] = {}
        with self.assertRaises(cost.InputError):
            self.estimate()

    def test_source_manifest_missing_or_mismatched_cli_options_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / "config.json"
            config.write_text(json.dumps(cost.serializable(self.config)))
            with self.assertRaises(cost.InputError):
                cost.build_report(FIXTURES / "terraform-show.json", config)
            self.config.pop("price_source")
            config.write_text(json.dumps(cost.serializable(self.config)))
            with self.assertRaises(cost.InputError):
                cost.build_report(FIXTURES / "terraform-show.json", config,
                                  FIXTURES / "retail-recorded.json")

    def test_node_specs_resource_and_type_rollups_reconcile(self):
        second = copy.deepcopy(self.resources[0])
        second["address"] = VM.replace("[0]", "[1]")
        second["id"] = None
        self.resources.append(second)
        self.config["bindings"][f'{second["address"]}::compute'] = copy.deepcopy(
            self.config["bindings"][f"{VM}::compute"])
        skus = [{
            "name": "Standard_B2s", "resourceType": "virtualMachines", "locations": ["eastus"],
            "capabilities": [{"name": "vCPUs", "value": "2"}, {"name": "MemoryGB", "value": "4"}],
        }]
        source = {"source": "SYNTHETIC Resource SKUs format fixture",
                  "retrieved_at": "2026-10-01T00:00:00Z"}
        cost.enrich_specs(self.resources, skus, source, self.now)
        result = self.estimate()
        cost.add_breakdowns(self.resources, result)
        rollup = result["type_rollups"][0]
        self.assertEqual(rollup["physical_count"], 2)
        self.assertEqual(rollup["node_count"], 2)
        self.assertEqual(rollup["vcpu_per_node"], Decimal(2))
        self.assertEqual(rollup["memory_gb_per_node"], Decimal(4))
        self.assertEqual(rollup["compute_hourly_rate"], Decimal(".0416"))
        self.assertEqual(rollup["compute_per_node_period"], Decimal("30.9504"))
        self.assertEqual(rollup["compute_group_period"], Decimal("61.9008"))
        self.assertEqual(rollup["priced_subtotal"], result["priced_subtotal"])
        self.assertEqual(sum(item["priced_subtotal"] for item in result["resource_breakdown"]),
                         result["priced_subtotal"])
        self.assertEqual(rollup["disk_count"], 2)
        disk = result["resource_breakdown"][0]["disks"][0]
        self.assertEqual(disk["type"], "Premium_LRS")
        self.assertIsNone(disk["size_gb"])
        self.assertIsNone(disk["iops"])
        self.assertIsNone(rollup["total"])

    def test_no_sku_export_never_inferrs_cpu_ram_from_size_name(self):
        cost.enrich_specs(self.resources, None, None, self.now)
        specs = self.resources[0]["specifications"]
        self.assertEqual(specs["node_role"], "admin")
        self.assertIsNone(specs["vcpu"])
        self.assertIsNone(specs["memory_gb"])

    def test_duplicate_or_mismatched_sku_export_is_not_guessed(self):
        sku = {"name": "Standard_B2s", "resourceType": "virtualMachines",
               "locations": ["westus"], "capabilities": [{"name": "vCPUs", "value": "2"}]}
        source = {"source": "Synthetic", "retrieved_at": "2026-10-01T00:00:00Z"}
        cost.enrich_specs(self.resources, [sku], source, self.now)
        self.assertIsNone(self.resources[0]["specifications"]["vcpu"])
        with self.assertRaises(cost.InputError):
            cost.enrich_specs(self.resources, [sku, sku], source, self.now)

    def test_actual_type_rollups_reconcile_separately(self):
        cost.enrich_specs(self.resources, None, None, self.now)
        billed = self.billed()
        cost.add_actual_rollups(self.resources, billed)
        self.assertEqual(billed["type_rollups"][0]["physical_count"], 1)
        self.assertEqual(billed["type_rollups"][0]["billing_records"], 2)
        self.assertEqual(sum(item["subtotal"] for item in billed["type_rollups"]), billed["subtotal"])
        self.assertEqual(billed["type_rollups"][0]["total"], Decimal(".20"))
        self.assertEqual(billed["type_rollups"][0]["period"], self.manifest["period"])

    def test_native_sku_envelope_and_explicit_provisioned_disk_specs(self):
        source = {"source": "Synthetic native REST shape", "retrieved_at": "2026-10-01T00:00:00Z"}
        document = {"value": [{
            "resourceType": "virtualMachines", "name": "Standard_B2s", "locations": ["eastus"],
            "capabilities": [{"name": "vCPUs", "value": "4"},
                             {"name": "vCPUsAvailable", "value": "2"},
                             {"name": "MemoryGB", "value": "4"}],
        }]}
        self.resources.append({
            "address": "disk", "type": "azurerm_managed_disk", "region": "eastus",
            "attributes": {"storage_account_type": "Premium_LRS", "disk_size_gb": 32,
                           "disk_iops_read_write": 120, "disk_mbps_read_write": 25},
        })
        cost.enrich_specs(self.resources, document, source, self.now)
        self.assertEqual(self.resources[0]["specifications"]["vcpu"], Decimal(2))
        disk = self.resources[1]["specifications"]["disks"][0]
        self.assertEqual(disk["size_gb"], 32)
        self.assertEqual(disk["iops"], 120)
        self.assertEqual(disk["throughput_mb_per_second"], 25)
        document["nextLink"] = "https://management.azure.com/next"
        with self.assertRaises(cost.InputError):
            cost.enrich_specs(self.resources, document, source, self.now)

    def test_full_cli_with_billing_and_sku_export(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            self.config["actuals"] = self.manifest
            self.config["sku_source"] = {"source": "Synthetic capabilities",
                                         "retrieved_at": "2026-10-01T00:00:00Z"}
            config = directory / "config.json"
            config.write_text(json.dumps(cost.serializable(self.config)))
            skus = directory / "skus.json"
            skus.write_text(json.dumps([{
                "name": "Standard_B2s", "resourceType": "virtualMachines", "locations": ["eastus"],
                "capabilities": [{"name": "vCPUs", "value": "2"}, {"name": "MemoryGB", "value": "4"}],
            }]))
            prefix = directory / "full-cost-report"
            result = subprocess.run([
                sys.executable, str(ROOT / "scripts/cost_report.py"),
                "--terraform-json", str(FIXTURES / "terraform-show.json"),
                "--config", str(config), "--prices", str(FIXTURES / "retail-recorded.json"),
                "--billing-csv", str(FIXTURES / "billing-synthetic.csv"),
                "--sku-inventory", str(skus), "--output-prefix", str(prefix),
            ], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(Path(str(prefix) + ".json").read_text())
            self.assertEqual(report["resources"][0]["specifications"]["vcpu"], "2")
            self.assertEqual(report["actuals"]["subtotal"], "0.20")
            self.assertEqual(report["estimates"]["priced_subtotal"], "30.9504")
            self.assertIsNone(report["estimates"]["total"])
            self.assertEqual(report["actuals"]["type_rollups"][0]["subtotal"], "0.20")
            with Path(str(prefix) + ".csv").open(newline="") as handle:
                rows = list(csv.DictReader(handle))
            node = next(row for row in rows if row["category"] == "resource_breakdown")
            self.assertEqual(node["node_role"], "admin")
            self.assertEqual(node["physical_count"], "1")
            self.assertEqual(node["vcpu"], "2")
            self.assertEqual(node["compute_hourly_rate"], "0.0416")
            self.assertEqual(node["compute_period_cost"], "30.9504")
            self.assertTrue(any(row["category"] == "actual_type_rollup" for row in rows))

    def test_invalid_config_and_json_duplicate_keys(self):
        for value in ("NaN", "Infinity", "-1", True, None, "0.00000000000001"):
            with self.subTest(value=value), self.assertRaises(cost.InputError):
                cost.number(value)
        with self.assertRaises(cost.InputError):
            json.loads('{"currency":"USD","currency":"EUR"}',
                       object_pairs_hook=cost.unique_object)
        self.config["hours"] = "745"
        with self.assertRaises(cost.InputError):
            self.estimate()
        self.config["hours"] = "744"
        self.config["typo"] = True
        with self.assertRaises(cost.InputError):
            self.estimate()

    def test_cli_json_csv_txt_reconcile_and_private_outputs(self):
        with tempfile.TemporaryDirectory() as tmp:
            prefix = Path(tmp) / "example-cost-report"
            command = [sys.executable, str(ROOT / "scripts/cost_report.py"),
                       "--terraform-json", str(FIXTURES / "terraform-show.json"),
                       "--config", str(FIXTURES / "config.json"),
                       "--prices", str(FIXTURES / "retail-recorded.json"),
                       "--output-prefix", str(prefix)]
            result = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(Path(str(prefix) + ".json").read_text())
            self.assertEqual(report["estimates"]["priced_subtotal"], "30.9504")
            self.assertIsNone(report["actuals"]["subtotal"])
            with Path(str(prefix) + ".csv").open(newline="") as handle:
                csv_rows = list(csv.DictReader(handle))
            txt = Path(str(prefix) + ".txt").read_text()
            expected = list(cost.tabular_rows(report))
            self.assertEqual(len(expected), len(csv_rows))
            for expected_row, csv_row in zip(expected, csv_rows):
                self.assertEqual(list(csv_row.values()),
                                 ["" if value is None else str(value) for value in expected_row])
                for value in expected_row:
                    if value is not None:
                        self.assertIn(str(value), txt)
            estimate_rows = [r for r in csv_rows if r["category"] == "estimates" and
                             r["status"] == "priced"]
            self.assertEqual(sum((Decimal(r["amount"]) for r in estimate_rows), Decimal(0)),
                             Decimal(report["estimates"]["priced_subtotal"]))
            for suffix in (".json", ".csv", ".txt"):
                self.assertEqual(os.stat(str(prefix) + suffix).st_mode & 0o777, 0o600)
            command[command.index("--config") + 1] = str(Path(tmp) / "absent.json")
            failure = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(failure.returncode, 2)
            self.assertIn("cost-report:", failure.stderr)
            self.assertNotIn("Traceback", failure.stderr)


if __name__ == "__main__":
    unittest.main()
