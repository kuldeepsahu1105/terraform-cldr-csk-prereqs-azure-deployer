import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent.parent
WORKFLOW = ROOT / "scripts" / "yaml_workflow.py"


class YamlWorkflowTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.repo = self.directory / "repo"
        (self.repo / "scripts").mkdir(parents=True)
        self.workflow = self.repo / "scripts" / "yaml_workflow.py"
        shutil.copy(WORKFLOW, self.workflow)
        shutil.copy(ROOT / "variables.tf", self.repo / "variables.tf")
        self.terraform = self.directory / "terraform"
        self.log = self.directory / "calls.jsonl"
        self.plan = self.directory / "test.tfplan"
        self.config = self.directory / "input.yaml"
        self.config.write_text("prefix: test\nbastion_http01_enabled: false\n", encoding="utf-8")
        real_terraform = shutil.which("terraform")
        if not real_terraform:
            self.skipTest("Terraform is required")
        self.terraform.write_text(
            f"""#!{sys.executable}
import json, os, pathlib, sys
args = sys.argv[1:]
if 'console' in args:
    os.execv({real_terraform!r}, [{real_terraform!r}] + args)
with open(os.environ['TEST_LOG'], 'a', encoding='utf-8') as log:
    log.write(json.dumps(args) + '\\n')
if 'workspace' in args:
    print(os.environ.get('TEST_WORKSPACE', 'test'))
elif 'show' in args:
    print(json.dumps({{'variables': {{'prefix': {{'value': os.environ.get('TEST_PLAN_PREFIX', 'test')}}}}, 'resource_changes': json.loads(os.environ.get('TEST_CHANGES', '[]')), 'resource_drift': json.loads(os.environ.get('TEST_DRIFT', '[]'))}}))
elif 'plan' in args:
    if os.environ.get('TEST_PLAN_FAIL'):
        sys.exit(1)
    var_path = pathlib.Path(next(v.split('=', 1)[1] for v in args if v.startswith('-var-file=')))
    assert var_path.stat().st_mode & 0o777 == 0o600
    with open(os.environ['TEST_INPUTS'], 'w', encoding='utf-8') as output:
        output.write(var_path.read_text(encoding='utf-8'))
    pathlib.Path(next(v.split('=', 1)[1] for v in args if v.startswith('-out='))).write_text('mock plan')
""",
            encoding="utf-8",
        )
        self.terraform.chmod(0o700)
        self.env = os.environ.copy()
        for key in list(self.env):
            if key == "TF_CLI_ARGS" or key.startswith("TF_CLI_ARGS_"):
                del self.env[key]
        self.env.update({
            "PREFIX": "test",
            "PLAN_FILE": str(self.plan),
            "YAML_CONFIG": str(self.config),
            "TF": str(self.terraform),
            "TEST_LOG": str(self.log),
            "TEST_INPUTS": str(self.directory / "inputs.json"),
        })

    def call(self, action):
        return subprocess.run(
            [sys.executable, str(self.workflow), action],
            cwd=self.repo, env=self.env, capture_output=True, text=True, check=False,
        )

    def calls(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def test_plan_and_apply_saved_plan(self):
        result = self.call("plan")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads((self.directory / "inputs.json").read_text()), {
            "prefix": "test", "bastion_http01_enabled": False,
        })
        self.assertEqual(self.plan.stat().st_mode & 0o777, 0o600)
        self.assertFalse(Path(next(arg.split("=", 1)[1] for arg in self.calls()[-1] if arg.startswith("-var-file="))).exists())
        self.env["YAML_CONFIG"] = ""
        result = self.call("apply")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls()[-1][-2:], ["apply", str(self.plan)])

    def test_sample_is_valid_yaml_input(self):
        sample = (ROOT / "terraform-inputs.yaml.sample").read_text(encoding="utf-8")
        self.config.write_text(sample.replace('prefix: "awcdev"', 'prefix: "test"'), encoding="utf-8")
        result = self.call("plan")
        self.assertEqual(result.returncode, 0, result.stderr)
        values = json.loads((self.directory / "inputs.json").read_text(encoding="utf-8"))
        self.assertFalse(values["bastion_enable_http"])
        self.assertFalse(values["bastion_http01_enabled"])

    def test_rejects_bad_inputs_before_planning(self):
        for yaml in ("prefix: other\n", "prefix: test\nunknown_key: 1\n", "- not-a-mapping\n", "bad: [\n"):
            with self.subTest(yaml=yaml):
                self.config.write_text(yaml, encoding="utf-8")
                self.assertNotEqual(self.call("plan").returncode, 0)
                self.assertFalse(self.plan.exists())
        self.assertFalse(any("plan" in call for call in self.calls()))

    def test_rejects_wrong_workspace_and_existing_plan(self):
        self.env["TEST_WORKSPACE"] = "other"
        self.assertNotEqual(self.call("plan").returncode, 0)
        self.assertFalse(self.plan.exists())
        self.env["TEST_WORKSPACE"] = "test"
        self.plan.write_text("previous plan", encoding="utf-8")
        self.assertNotEqual(self.call("plan").returncode, 0)
        self.assertEqual(self.plan.read_text(), "previous plan")
        self.assertFalse(any("plan" in call for call in self.calls()))

    def test_apply_requires_saved_plan_without_yaml(self):
        self.plan.write_text("mock plan", encoding="utf-8")
        self.assertNotEqual(self.call("apply").returncode, 0)
        self.env["YAML_CONFIG"] = ""
        self.plan.unlink()
        self.assertNotEqual(self.call("apply").returncode, 0)
        self.assertFalse(any("apply" in call for call in self.calls()))

    def test_apply_rejects_mismatched_saved_plan_prefix(self):
        self.plan.write_text("mock plan", encoding="utf-8")
        self.env["YAML_CONFIG"] = ""
        self.env["TEST_PLAN_PREFIX"] = "other"
        self.assertNotEqual(self.call("apply").returncode, 0)
        self.assertFalse(any("apply" in call for call in self.calls()))

    def test_auto_loaded_variable_files_are_rejected(self):
        for name in ("terraform.tfvars", "terraform.tfvars.json", "other.auto.tfvars", "other.auto.tfvars.json"):
            with self.subTest(name=name):
                path = self.repo / name
                path.write_text("", encoding="utf-8")
                result = self.call("plan")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(name, result.stderr)
                self.assertFalse(self.plan.exists())
                path.unlink()
        self.assertFalse(any("plan" in call for call in self.calls()))

    def test_failed_plan_can_be_retried(self):
        self.env["TEST_PLAN_FAIL"] = "1"
        self.assertNotEqual(self.call("plan").returncode, 0)
        self.assertFalse(self.plan.exists())
        del self.env["TEST_PLAN_FAIL"]
        self.assertEqual(self.call("plan").returncode, 0)

    def test_cli_argument_injection_is_rejected(self):
        self.env["TF_CLI_ARGS_plan"] = "-destroy"
        self.assertNotEqual(self.call("plan").returncode, 0)
        self.assertFalse(self.plan.exists())
        self.assertFalse(self.calls())

    def test_apply_blocks_protected_destruction_and_replacement(self):
        self.plan.write_text("mock plan", encoding="utf-8")
        self.env["YAML_CONFIG"] = ""
        addresses = (
            'module.admin.azurerm_linux_virtual_machine.admin[0]',
            'module.admin.azurerm_network_interface.admin[0]',
            'module.admin.azurerm_public_ip.admin[0]',
            'module.network.azurerm_subnet_network_security_group_association.public["public-1"]',
        )
        for address in addresses:
            for actions in (["delete"], ["delete", "create"], ["create", "delete"], ["forget"]):
                with self.subTest(address=address, actions=actions):
                    self.env["TEST_CHANGES"] = json.dumps([{"address": address, "change": {"actions": actions}}])
                    self.assertNotEqual(self.call("apply").returncode, 0)
        self.env["TEST_CHANGES"] = json.dumps([{
            "address": "module.admin.azurerm_network_interface.new[0]",
            "previous_address": addresses[1],
            "change": {"actions": ["delete", "create"]},
        }])
        self.assertNotEqual(self.call("apply").returncode, 0)
        self.assertFalse(any("apply" in call for call in self.calls()))

    def test_apply_permits_asg_opt_out_and_protected_noops(self):
        self.plan.write_text("mock plan", encoding="utf-8")
        self.env["YAML_CONFIG"] = ""
        self.env["TEST_CHANGES"] = json.dumps([
            {"address": "azurerm_application_security_group.admin_http[0]", "change": {"actions": ["delete"]}},
            {"address": "azurerm_network_interface_application_security_group_association.admin_http[0]", "change": {"actions": ["delete"]}},
            {"address": "module.admin.azurerm_network_interface.admin[0]", "change": {"actions": ["no-op"]}},
        ])
        self.assertEqual(self.call("apply").returncode, 0)

    def test_apply_blocks_drift_recreation_for_protected_resources(self):
        self.plan.write_text("mock plan", encoding="utf-8")
        self.env["YAML_CONFIG"] = ""
        addresses = (
            'module.admin.azurerm_linux_virtual_machine.admin[0]',
            'module.admin.azurerm_network_interface.admin[0]',
            'module.admin.azurerm_public_ip.admin[0]',
            'module.network.azurerm_subnet_network_security_group_association.public["public-1"]',
        )
        for address in addresses:
            for moved in (False, True):
                with self.subTest(address=address, moved=moved):
                    drift = {"address": "module.admin.moved.example[0]" if moved else address,
                             "change": {"actions": ["delete"]}}
                    if moved:
                        drift["previous_address"] = address
                    self.env["TEST_DRIFT"] = json.dumps([drift])
                    self.env["TEST_CHANGES"] = json.dumps([{"address": address, "change": {"actions": ["create"]}}])
                    self.assertNotEqual(self.call("apply").returncode, 0)
        self.assertFalse(any("apply" in call for call in self.calls()))

    def test_apply_blocks_attachment_changes_and_unknowns(self):
        self.plan.write_text("mock plan", encoding="utf-8")
        self.env["YAML_CONFIG"] = ""
        cases = (
            ('module.admin.azurerm_network_interface.admin[0]', "ip_configuration",
             [{"subnet_id": "subnet", "public_ip_address_id": "pip"}],
             [{"subnet_id": "subnet", "public_ip_address_id": None}]),
            ('module.admin.azurerm_linux_virtual_machine.admin[0]', "network_interface_ids", ["nic"], []),
            ('module.network.azurerm_subnet_network_security_group_association.public["public-1"]',
             "network_security_group_id", "nsg", "other-nsg"),
            ('module.admin.azurerm_public_ip.admin[0]', "ip_address", "192.0.2.1", "192.0.2.2"),
        )
        for address, field, before, after in cases:
            values = {}
            if "public_ip.admin" in address:
                values = {"ip_address": "192.0.2.1", "allocation_method": "Static",
                          "sku": "Standard", "sku_tier": "Regional", "ip_version": "IPv4",
                          "public_ip_prefix_id": None, "zones": []}
            elif "subnet_network_security_group_association" in address:
                values = {"subnet_id": "subnet", "network_security_group_id": "nsg"}
            initial = {**values, field: before}
            updated = {**values, field: after}
            base = {"address": address, "change": {"actions": ["update"],
                    "before": initial, "after": updated}}
            for section in ("TEST_CHANGES", "TEST_DRIFT"):
                with self.subTest(address=address, section=section):
                    self.env[section] = json.dumps([base])
                    self.assertNotEqual(self.call("apply").returncode, 0)
                    del self.env[section]
        self.env["TEST_CHANGES"] = json.dumps([{
            "address": cases[0][0],
            "change": {"actions": ["update"], "before": {cases[0][1]: cases[0][2]},
                       "after": {cases[0][1]: cases[0][2]},
                       "after_unknown": {cases[0][1]: [{"public_ip_address_id": True}]}},
        }])
        self.assertNotEqual(self.call("apply").returncode, 0)
        self.assertFalse(any("apply" in call for call in self.calls()))

    def test_apply_permits_nic_tag_update_with_unchanged_configuration(self):
        self.plan.write_text("mock plan", encoding="utf-8")
        self.env["YAML_CONFIG"] = ""
        configuration = [{"name": "primary", "subnet_id": "subnet", "public_ip_address_id": "pip"}]
        self.env["TEST_CHANGES"] = json.dumps([{
            "address": "module.admin.azurerm_network_interface.admin[0]",
            "change": {"actions": ["update"], "before": {"ip_configuration": configuration, "tags": {}},
                       "after": {"ip_configuration": configuration, "tags": {"Owner": "team"}},
                       "after_unknown": {"ip_configuration": [{"primary": False}]}},
        }])
        self.assertEqual(self.call("apply").returncode, 0)

    def test_apply_rejects_malformed_resource_changes(self):
        self.plan.write_text("mock plan", encoding="utf-8")
        self.env["YAML_CONFIG"] = ""
        for changes in (None, [{}], [{"address": "x", "change": {"actions": []}}],
                        [{"address": "x", "change": {"actions": ["unsupported"]}}]):
            with self.subTest(changes=changes):
                self.env["TEST_CHANGES"] = json.dumps(changes)
                self.assertNotEqual(self.call("apply").returncode, 0)
        self.assertFalse(any("apply" in call for call in self.calls()))


if __name__ == "__main__":
    unittest.main()
