import copy
import importlib.util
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


if __name__ == "__main__":
    unittest.main()
