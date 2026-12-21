import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent.parent


class PrivateTagUpgradeTests(unittest.TestCase):
    def test_existing_plural_tag_migrates_in_place(self):
        with tempfile.TemporaryDirectory(prefix="azure-tag-upgrade-") as directory:
            root = Path(directory)
            for path in ROOT.glob("*.tf"):
                shutil.copy(path, root / path.name)
            shutil.copy(ROOT / ".terraform.lock.hcl", root / ".terraform.lock.hcl")
            shutil.copytree(ROOT / "modules", root / "modules")
            shutil.copytree(ROOT / "files", root / "files")
            legacy = root / "modules" / "network_legacy"
            shutil.copytree(root / "modules" / "network", legacy)
            source = legacy / "main.tf"
            contents = source.read_text(encoding="utf-8")
            new = '''      source_address_prefix      = security_rule.value.singleton_service_tag ? security_rule.value.source_address_prefixes[0] : null
      source_address_prefixes    = security_rule.value.singleton_service_tag ? null : security_rule.value.source_address_prefixes'''
            old = "      source_address_prefixes    = security_rule.value.source_address_prefixes"
            self.assertEqual(contents.count(new), 1)
            source.write_text(contents.replace(new, old), encoding="utf-8")
            (root / "tests").mkdir()
            test_source = (ROOT / "tests" / "private_source_tags.tftest.hcl").read_text(encoding="utf-8")
            setup = test_source.split('run "fresh_tag"')[0]
            blocks = []
            for name, module, command in (
                ("legacy_apply", "network_legacy", "apply"),
                ("upgrade_plan", "network", "plan"),
                ("upgrade_apply", "network", "apply"),
                ("upgrade_rerun", "network", "plan"),
            ):
                blocks.append(f'''
run "{name}" {{
  command = {command}
  state_key = "private-upgrade"
  module {{
    source = "./modules/{module}"
  }}
  variables {{
    private_inbound_rules = [
      {{ name = "tag-allow", priority = 200, destination_port_ranges = ["443"], source_address_prefixes = ["AzureLoadBalancer"] }},
    ]
  }}
}}
''')
            (root / "tests" / "upgrade.tftest.hcl").write_text(setup + "".join(blocks), encoding="utf-8")
            init = subprocess.run(
                ["terraform", f"-chdir={root}", "init", "-backend=false", "-input=false",
                 "-lockfile=readonly", f"-plugin-dir={ROOT / '.terraform' / 'providers'}", "-no-color"],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(init.returncode, 0, init.stderr)
            result = subprocess.run(
                ["terraform", f"-chdir={root}", "test", "-json", "-verbose", "-filter=tests/upgrade.tftest.hcl"],
                capture_output=True, text=True, check=False,
            )
            if result.returncode:
                errors = [event for event in map(json.loads, result.stdout.splitlines()) if event["type"] == "diagnostic"]
                self.fail(f"Terraform upgrade test failed: {errors}")
            plans = {event["@testrun"]: event["test_plan"] for event in map(json.loads, result.stdout.splitlines())
                     if event["type"] == "test_plan"}
            upgrade = {change["address"]: change["change"] for change in plans["upgrade_plan"]["resource_changes"]}
            nsg = upgrade["azurerm_network_security_group.private"]
            self.assertEqual(nsg["actions"], ["update"])
            self.assertEqual(nsg["before"]["security_rule"][0]["source_address_prefixes"], ["AzureLoadBalancer"])
            self.assertEqual(nsg["after"]["security_rule"][0]["source_address_prefix"], "AzureLoadBalancer")
            self.assertIsNone(nsg["after"]["security_rule"][0]["source_address_prefixes"])
            for address in ('azurerm_subnet_network_security_group_association.private["private-1"]',
                            'azurerm_subnet_network_security_group_association.public["public-1"]'):
                self.assertEqual(upgrade[address]["actions"], ["no-op"])
            rerun = {change["address"]: change["change"]["actions"]
                     for change in plans["upgrade_rerun"]["resource_changes"]}
            self.assertEqual(rerun["azurerm_network_security_group.private"], ["no-op"])


if __name__ == "__main__":
    unittest.main()
