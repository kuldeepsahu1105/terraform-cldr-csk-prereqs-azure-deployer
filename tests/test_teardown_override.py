import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent.parent


class TeardownOverrideTests(unittest.TestCase):
    def test_explicit_destroy_override(self):
        with tempfile.TemporaryDirectory(prefix="azure-teardown-test-") as directory:
            root = Path(directory)
            for path in ROOT.glob("*.tf"):
                shutil.copy(path, root / path.name)
            shutil.copy(ROOT / ".terraform.lock.hcl", root / ".terraform.lock.hcl")
            shutil.copytree(ROOT / "modules", root / "modules")
            shutil.copytree(ROOT / "files", root / "files")
            (root / ".terraform").symlink_to(ROOT / ".terraform", target_is_directory=True)
            (root / "tests").mkdir()
            source = (ROOT / "tests" / "bastion_http.tftest.hcl").read_text(encoding="utf-8")
            setup = source.split('run "enable_http01"')[0]
            (root / "tests" / "teardown.tftest.hcl").write_text(
                setup + '''
run "teardown" {
  command = plan
  variables {
    manage_subnet_nsg_associations = false
  }
}
''', encoding="utf-8",
            )
            command = ["terraform", f"-chdir={root}", "test", "-json", "-verbose", "-filter=tests/teardown.tftest.hcl"]
            blocked = subprocess.run(command, capture_output=True, text=True, check=False)
            self.assertNotEqual(blocked.returncode, 0)
            self.assertIn("prevent_destroy", blocked.stdout)

            shutil.copy(ROOT / "docs" / "public-nsg-destroy-override.tf.example",
                        root / "modules" / "network" / "teardown_override.tf")
            allowed = subprocess.run(command, capture_output=True, text=True, check=False)
            self.assertEqual(allowed.returncode, 0, allowed.stderr)
            events = [json.loads(line) for line in allowed.stdout.splitlines()]
            plan = next(event["test_plan"] for event in events
                        if event["type"] == "test_plan" and event["@testrun"] == "teardown")
            changes = {change["address"]: change["change"]["actions"]
                       for change in plan["resource_changes"]}
            self.assertEqual(changes['module.network.azurerm_subnet_network_security_group_association.public["public-1"]'], ["delete"])
            self.assertEqual(changes["module.admin.azurerm_linux_virtual_machine.admin[0]"], ["no-op"])
            self.assertTrue(all("create" not in actions for actions in changes.values()))


if __name__ == "__main__":
    unittest.main()
