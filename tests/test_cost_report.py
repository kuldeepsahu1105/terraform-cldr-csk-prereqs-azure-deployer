import copy
import csv
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("cost_report", ROOT / "scripts/cost_report.py")
reporter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(reporter)


def examples():
    vm = {"address": "module.admin.azurerm_linux_virtual_machine.admin[0]",
          "mode": "managed", "type": "azurerm_linux_virtual_machine",
          "provider_name": "registry.terraform.io/hashicorp/azurerm",
          "values": {"id": None, "location": "eastus", "size": "Standard_D2s_v3",
                     "source_image_reference": [{"publisher": "Canonical",
                                                 "offer": "ubuntu-24_04-lts", "sku": "server"}],
                     "admin_password": "must-not-appear"}}
    inventory = {"format_version": "1.2", "planned_values": {"root_module": {
        "child_modules": [{"resources": [vm]}],
        "resources": [{"address": "azurerm_nat_gateway.nat", "mode": "managed",
                       "type": "azurerm_nat_gateway",
                       "provider_name": "registry.terraform.io/hashicorp/azurerm", "values": {}}]}}}
    config = {"schema_version": 1, "region": "eastus", "currency": "USD",
              "period": {"start": "2025-01-01T00:00:00Z", "end": "2025-01-02T00:00:00Z"},
              "vm_price_bindings": {"Standard_D2s_v3": {"meterId": "meter", "skuId": "sku"}}}
    price = {"serviceName": "Virtual Machines", "armSkuName": "Standard_D2s_v3",
             "armRegionName": "eastus", "currencyCode": "USD", "type": "Consumption",
             "meterId": "meter", "skuId": "sku", "productName": "Virtual Machines Dsv3 Series",
             "meterName": "D2s v3", "skuName": "D2s v3", "unitOfMeasure": "1 Hour",
             "isPrimaryMeterRegion": True, "tierMinimumUnits": 0, "retailPrice": 0.1,
             "effectiveStartDate": "2024-01-01T00:00:00Z"}
    prices = {"schema_version": 1, "source": "azure-retail-prices",
              "collected_at": "2025-01-03T00:00:00Z",
              "response": {"Items": [price], "NextPageLink": None}}
    billing = {"schema_version": 1, "source": "azure-cost-management-query",
               "collected_at": "2025-01-03T00:00:00Z",
               "scope": "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/example",
               "request": {"type": "ActualCost", "timeframe": "Custom",
                           "timePeriod": {"from": "2025-01-01T00:00:00Z", "to": "2025-01-01T23:59:59Z"},
                           "dataset": {"granularity": "None", "aggregation": {
                               "totalCost": {"name": "PreTaxCost", "function": "Sum"}}}},
               "response": {"properties": {"columns": [{"name": "PreTaxCost"}, {"name": "Currency"}],
                                           "rows": [[-0.25, "USD"]], "nextLink": None}}}
    return inventory, prices, config, billing


class CostReportTests(unittest.TestCase):
    def setUp(self):
        self.inventory, self.prices, self.config, self.billing = examples()

    def generate(self):
        return reporter.generate(self.inventory, self.prices, self.config, self.billing, {})

    def test_scopes_and_partial_estimate(self):
        report = self.generate()
        line = report["estimates"]["lines"][0]
        self.assertEqual(line["quantity_hours"], "24")
        self.assertEqual(line["amount"], "2.40")
        self.assertEqual(line["price"]["meter_id"], "meter")
        self.assertIsNone(report["estimates"]["complete_total"])
        self.assertEqual(report["actuals"]["subtotal"], "-0.25")
        self.assertEqual(len(report["resources"]), 2)
        self.assertNotIn("must-not-appear", json.dumps(report))

    def test_missing_data_never_implies_zero(self):
        self.config["vm_price_bindings"] = {}
        self.billing["response"]["properties"]["rows"] = []
        report = self.generate()
        self.assertIsNone(report["estimates"]["lines"][0]["amount"])
        self.assertIsNone(report["estimates"]["priced_subtotal"])
        self.assertIsNone(report["actuals"]["subtotal"])
        self.assertEqual(report["actuals"]["status"], "unavailable")
        self.billing = None
        self.assertEqual(self.generate()["actuals"]["status"], "unavailable")

    def test_unknown_image_or_region_is_not_priced(self):
        vm = self.inventory["planned_values"]["root_module"]["child_modules"][0]["resources"][0]
        vm["values"]["location"] = None
        self.assertIsNone(self.generate()["estimates"]["lines"][0]["amount"])
        vm["values"]["location"] = "eastus"
        vm["values"]["source_image_reference"][0]["offer"] = "other"
        self.assertIsNone(self.generate()["estimates"]["lines"][0]["amount"])

    def test_reject_wrong_or_ambiguous_prices(self):
        for field, value in (("productName", "Virtual Machines Dsv3 Series Windows"),
                             ("meterName", "D2s v3 Spot"), ("armRegionName", "westus"),
                             ("unitOfMeasure", "1 Month"), ("tierMinimumUnits", 1),
                             ("isPrimaryMeterRegion", None)):
            with self.subTest(field=field):
                original = self.prices["response"]["Items"][0][field]
                self.prices["response"]["Items"][0][field] = value
                with self.assertRaises(reporter.ReportError):
                    self.generate()
                self.prices["response"]["Items"][0][field] = original
        other = copy.deepcopy(self.prices["response"]["Items"][0])
        other["effectiveStartDate"] = "2025-01-01T12:00:00Z"
        self.prices["response"]["Items"].append(other)
        with self.assertRaises(reporter.ReportError):
            self.generate()

    def test_reject_partial_or_filtered_billing(self):
        self.billing["response"]["properties"]["nextLink"] = "https://example.test/next"
        with self.assertRaises(reporter.ReportError):
            self.generate()
        self.billing["response"]["properties"]["nextLink"] = None
        self.billing["request"]["dataset"]["filter"] = {}
        with self.assertRaises(reporter.ReportError):
            self.generate()

    def test_reject_incomplete_inventory_and_price_pagination(self):
        self.inventory["complete"] = False
        with self.assertRaises(reporter.ReportError):
            self.generate()
        self.inventory["complete"] = True
        self.prices["response"]["NextPageLink"] = "https://example.test/next"
        with self.assertRaises(reporter.ReportError):
            self.generate()

    def test_cli_writes_private_outputs_and_preserves_on_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            for name in ("inventory", "prices", "config", "billing"):
                (path / f"{name}.json").write_text(json.dumps(getattr(self, name)))
            command = [sys.executable, str(ROOT / "scripts/cost_report.py")]
            for name in ("inventory", "prices", "config", "billing"):
                command += ["--" + name, str(path / f"{name}.json")]
            command += ["--output", str(path / "example")]
            completed = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(completed.returncode, 0, completed.stderr)
            for suffix in (".json", ".txt", ".csv"):
                self.assertEqual(os.stat(path / ("example" + suffix)).st_mode & 0o777, 0o600)
            saved = (path / "example.json").read_bytes()
            self.prices["response"]["NextPageLink"] = "unconsumed"
            (path / "prices.json").write_text(json.dumps(self.prices))
            failed = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(failed.returncode, 2)
            self.assertIn("pagination", failed.stderr)
            self.assertEqual((path / "example.json").read_bytes(), saved)

    def test_nonprimary_regional_meter_and_future_estimate(self):
        self.prices["response"]["Items"][0]["isPrimaryMeterRegion"] = False
        self.config["period"] = {"start": "2027-01-01T00:00:00Z", "end": "2027-01-02T00:00:00Z"}
        self.assertEqual(self.generate()["estimates"]["lines"][0]["amount"], "2.40")

    def add_resource(self, kind, name, values):
        resource = {"address": f"{kind}.{name}", "mode": "managed", "type": kind,
                    "provider_name": "registry.terraform.io/hashicorp/azurerm", "values": values}
        self.inventory["planned_values"]["root_module"]["resources"].append(resource)
        return resource["address"]

    def bind(self, key, rate="0.1", extra_tier=None):
        service, product, sku, meter, unit, region = reporter.METERS[key]
        region = "eastus" if region == "regional" else region
        item = {"serviceName": service, "productName": product, "skuName": sku, "meterName": meter,
                "unitOfMeasure": unit, "armRegionName": region, "currencyCode": "USD",
                "type": "Consumption", "meterId": "meter-" + key, "skuId": "sku-" + key,
                "effectiveStartDate": "2024-01-01T00:00:00Z", "tierMinimumUnits": 0, "retailPrice": rate}
        self.prices["response"]["Items"].append(item)
        self.config.setdefault("price_bindings", {})[key] = {
            "meterId": item["meterId"], "skuId": item["skuId"]}
        if extra_tier is not None:
            higher = copy.deepcopy(item)
            higher["tierMinimumUnits"] = extra_tier
            self.prices["response"]["Items"].append(higher)
        return item

    def test_network_and_bastion_meters_and_explicit_usage(self):
        nat = self.add_resource("azurerm_nat_gateway", "n", {"location": "eastus", "sku_name": "Standard"})
        self.add_resource("azurerm_public_ip", "ip", {"location": "eastus", "sku": "Standard",
                                                       "allocation_method": "Static", "ip_version": "IPv4"})
        self.add_resource("azurerm_bastion_host", "b", {"location": "eastus", "sku": "Basic"})
        for key in ("nat_hours", "nat_data", "public_ip_hours", "bastion_hours"):
            self.bind(key)
        self.config["usage"] = {nat: {"nat_data_gb": "15"}}
        lines = {line["dimension"]: line for line in self.generate()["estimates"]["lines"]}
        self.assertEqual(lines["nat_hours"]["amount"], "2.40")
        self.assertEqual(lines["nat_data"]["amount"], "1.50")
        self.assertEqual(lines["public_ip_hours"]["amount"], "2.40")
        self.assertEqual(lines["bastion_hours"]["amount"], "2.40")
        del self.config["usage"][nat]["nat_data_gb"]
        line = next(line for line in self.generate()["estimates"]["lines"] if line["dimension"] == "nat_data")
        self.assertIsNone(line["amount"])

    def test_disk_requires_confirmed_tier_size_and_performance(self):
        vm = self.inventory["planned_values"]["root_module"]["child_modules"][0]["resources"][0]
        vm["values"]["os_disk"] = [{"disk_size_gb": 64, "storage_account_type": "Premium_LRS"}]
        address = vm["address"]
        self.bind("premium_disk:P6", "6")
        self.config["monthly_hours"] = "720"
        self.config["usage"] = {address: {"disk_tier": "P6", "disk_default_performance": True}}
        disk = next(line for line in self.generate()["estimates"]["lines"] if line["dimension"] == "premium_disk")
        self.assertEqual(disk["amount"], "0.20")
        vm["values"]["os_disk"][0]["disk_size_gb"] = None
        disk = next(line for line in self.generate()["estimates"]["lines"] if line["dimension"] == "premium_disk")
        self.assertIsNone(disk["amount"])
        vm["values"]["os_disk"][0]["disk_size_gb"] = 64
        vm["values"]["os_disk"][0]["managed_disk_id"] = "/disk/1"
        self.add_resource("azurerm_managed_disk", "duplicate", {"id": "/disk/1"})
        with self.assertRaisesRegex(reporter.ReportError, "duplicated"):
            self.generate()

    def test_storage_and_dns_tier_scope_and_no_quota_inference(self):
        account_id = "/subscriptions/example/resourceGroups/rg/providers/Microsoft.Storage/storageAccounts/a"
        account = self.add_resource("azurerm_storage_account", "a", {
            "id": account_id, "location": "eastus", "account_tier": "Standard",
            "account_replication_type": "ZRS", "account_kind": "StorageV2",
            "access_tier": "Hot", "is_hns_enabled": False})
        share = self.add_resource("azurerm_storage_share", "f", {
            "storage_account_id": account_id, "access_tier": "TransactionOptimized", "quota": 500})
        zone = self.add_resource("azurerm_dns_zone", "d", {})
        self.config["period"] = {"start": "2025-01-01T00:00:00Z", "end": "2025-02-01T00:00:00Z"}
        self.config["monthly_hours"] = "744"
        self.prices["collected_at"] = "2025-02-02T00:00:00Z"
        self.bind("blob_capacity", "0.02", 51200)
        self.bind("file_capacity", "0.08")
        self.bind("public_dns_zone", "0.5", 25)
        self.bind("public_dns_queries", "0.4", 1000)
        self.config["usage"] = {
            account: {"blob_average_gb": "100", "tier_scope_usage": {"blob_capacity": "200"}},
            share: {"file_average_gb": "10"},
            zone: {"dns_queries": "2000000", "tier_scope_usage": {
                "public_dns_zone": "5", "public_dns_queries": "2"}}}
        lines = {line["dimension"]: line for line in self.generate()["estimates"]["lines"]}
        self.assertEqual(lines["blob_capacity"]["amount"], "2.00")
        self.assertEqual(lines["file_capacity"]["amount"], "0.80")
        self.assertEqual(lines["public_dns_zone"]["amount"], "0.50")
        self.assertEqual(lines["public_dns_queries"]["amount"], "0.80")
        self.config["usage"][account]["tier_scope_usage"]["blob_capacity"] = "60000"
        del self.config["usage"][share]["file_average_gb"]
        del self.config["usage"][zone]["tier_scope_usage"]["public_dns_zone"]
        lines = {line["dimension"]: line for line in self.generate()["estimates"]["lines"]}
        for key in ("blob_capacity", "file_capacity", "public_dns_zone"):
            self.assertIsNone(lines[key]["amount"])
        rendered = reporter.render(self.generate())
        csv_lines = list(csv.DictReader(io.StringIO(rendered[".csv"])))
        file_line = next(row for row in csv_lines if row["dimension"] == "file_capacity")
        self.assertIn("Missing required usage", file_line["reason"])
        self.assertIn("Missing required usage", rendered[".txt"])
        json.loads(rendered[".json"])

    def test_wrong_meter_and_unproven_share_account(self):
        account_id = "/account/a"
        self.add_resource("azurerm_storage_account", "a", {"id": account_id, "location": "eastus",
                          "account_tier": "Standard", "account_replication_type": "ZRS", "account_kind": "StorageV2"})
        share = self.add_resource("azurerm_storage_share", "s", {"storage_account_id": None,
                                                                   "access_tier": "TransactionOptimized"})
        price = self.bind("file_capacity")
        self.config["monthly_hours"] = "720"
        self.config["usage"] = {share: {"file_average_gb": "20"}}
        line = next(line for line in self.generate()["estimates"]["lines"] if line["dimension"] == "file_capacity")
        self.assertIsNone(line["amount"])
        price["meterName"] = "unrelated"
        with self.assertRaisesRegex(reporter.ReportError, "wrong meter"):
            self.generate()

    def test_shared_tier_scope_cannot_understate_total_usage(self):
        first = self.add_resource("azurerm_dns_zone", "first", {})
        second = self.add_resource("azurerm_dns_zone", "second", {})
        self.config["period"] = {"start": "2025-01-01T00:00:00Z", "end": "2025-02-01T00:00:00Z"}
        self.bind("public_dns_zone", extra_tier=25)
        self.config["usage"] = {
            first: {"tier_scope_usage": {"public_dns_zone": "1"}},
            second: {"tier_scope_usage": {"public_dns_zone": "1"}}}
        with self.assertRaisesRegex(reporter.ReportError, "combined resource usage"):
            self.generate()
        self.config["usage"][second]["tier_scope_usage"]["public_dns_zone"] = "2"
        with self.assertRaisesRegex(reporter.ReportError, "inconsistent"):
            self.generate()

    def test_known_tiered_meter_without_higher_tier_stays_unknown(self):
        zone = self.add_resource("azurerm_dns_zone", "d", {})
        self.config["period"] = {"start": "2025-01-01T00:00:00Z", "end": "2025-02-01T00:00:00Z"}
        self.bind("public_dns_zone")
        self.config["usage"] = {zone: {"tier_scope_usage": {"public_dns_zone": "5"}}}
        line = next(line for line in self.generate()["estimates"]["lines"] if line["dimension"] == "public_dns_zone")
        self.assertIsNone(line["amount"])
        self.assertIn("no higher tier", line["reason"])

    def test_partial_month_and_unsupported_public_ip_are_unknown(self):
        zone = self.add_resource("azurerm_private_dns_zone", "d", {})
        self.add_resource("azurerm_public_ip", "ip", {"location": "eastus", "sku": "Standard",
                                                       "allocation_method": "Static", "ip_version": "IPv6"})
        self.bind("private_dns_zone", extra_tier=25)
        self.bind("public_ip_hours")
        self.config["usage"] = {zone: {"tier_scope_usage": {"private_dns_zone": "1"}}}
        lines = {line["dimension"]: line for line in self.generate()["estimates"]["lines"]}
        self.assertIsNone(lines["private_dns_zone"]["amount"])
        self.assertIsNone(lines["public_ip_hours"]["amount"])

    def test_dns_public_private_share_subscription_tier(self):
        private = self.add_resource("azurerm_private_dns_zone", "private", {})
        public = self.add_resource("azurerm_dns_zone", "public", {})
        self.bind("private_dns_queries")
        self.config["usage"] = {
            private: {"dns_queries": "2000000", "tier_scope_usage": {"private_dns_queries": "3"}},
            public: {"dns_queries": "2000000", "tier_scope_usage": {"public_dns_queries": "3"}}}
        line = next(line for line in self.generate()["estimates"]["lines"]
                    if line["dimension"] == "private_dns_queries")
        self.assertIsNone(line["amount"])
        self.bind("public_dns_queries", extra_tier=1000)
        with self.assertRaisesRegex(reporter.ReportError, "combined resource usage"):
            self.generate()
        self.config["usage"][private]["tier_scope_usage"]["private_dns_queries"] = "4"
        self.config["usage"][public]["tier_scope_usage"]["public_dns_queries"] = "4"
        lines = {line["dimension"]: line for line in self.generate()["estimates"]["lines"]}
        self.assertEqual(lines["private_dns_queries"]["amount"], "0.20")
        self.assertEqual(lines["public_dns_queries"]["amount"], "0.20")


if __name__ == "__main__":
    unittest.main()
