#!/usr/bin/env python3
"""Plan from YAML and apply only the resulting saved Terraform plan."""

import base64
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent.parent


def fail(message):
    raise ValueError(message)


def run(terraform, *arguments, **kwargs):
    return subprocess.run(
        [terraform, f"-chdir={ROOT}", *arguments],
        check=True,
        **kwargs,
    )


def has_unknown(value):
    if isinstance(value, dict):
        return any(has_unknown(item) for item in value.values())
    if isinstance(value, list):
        return any(has_unknown(item) for item in value)
    return value is not None and value is not False


def check_saved_plan(document, prefix):
    if not isinstance(document, dict):
        fail("Saved plan is not a JSON object; refusing apply.")
    if document.get("variables", {}).get("prefix", {}).get("value") != prefix:
        fail("Saved plan prefix does not match PREFIX.")
    protected = {
        "module.admin.azurerm_linux_virtual_machine.admin": ("network_interface_ids",),
        "module.admin.azurerm_network_interface.admin": ("ip_configuration",),
        "module.admin.azurerm_public_ip.admin": (
            "ip_address", "allocation_method", "sku", "sku_tier",
            "ip_version", "public_ip_prefix_id", "zones",
        ),
        "module.network.azurerm_subnet_network_security_group_association.public": (
            "subnet_id", "network_security_group_id",
        ),
    }
    valid_actions = {"no-op", "create", "read", "update", "delete", "forget"}
    for section in ("resource_changes", "resource_drift"):
        changes = document.get(section, [] if section == "resource_drift" else None)
        if not isinstance(changes, list):
            fail(f"Saved plan has an invalid {section} list; refusing apply.")
        for resource in changes:
            if not isinstance(resource, dict):
                fail("Saved plan has an invalid resource change; refusing apply.")
            address = resource.get("address")
            previous = resource.get("previous_address", "")
            change = resource.get("change")
            actions = change.get("actions") if isinstance(change, dict) else None
            if (not isinstance(address, str) or not isinstance(previous, str)
                    or not isinstance(actions, list) or not actions
                    or any(not isinstance(action, str) or action not in valid_actions for action in actions)):
                fail("Saved plan has an invalid resource action; refusing apply.")
            fields = next((fields for name, fields in protected.items()
                           if any(addr == name or addr.startswith(name + "[") for addr in (address, previous))), None)
            if fields is None:
                continue
            if "delete" in actions or "forget" in actions:
                fail(f"Saved plan has destructive action or drift for protected resource {address}.")
            if "update" in actions:
                before, after = change.get("before"), change.get("after")
                unknown = change.get("after_unknown", {})
                if not isinstance(before, dict) or not isinstance(after, dict) or not isinstance(unknown, dict):
                    fail(f"Cannot verify entry-point changes for {address}.")
                for field in fields:
                    if field not in before or field not in after or before[field] != after[field] or has_unknown(unknown.get(field)):
                        fail(f"Saved plan changes or cannot verify {field} for protected resource {address}.")


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ("plan", "apply"):
        fail("Expected plan or apply.")
    action = sys.argv[1]
    prefix = os.environ.get("PREFIX", "").strip()
    plan_name = os.environ.get("PLAN_FILE", "").strip()
    yaml_name = os.environ.get("YAML_CONFIG", "").strip()
    if not re.fullmatch(r"[a-z][a-z0-9-]{2,14}[a-z0-9]", prefix):
        fail("Set PREFIX to the deployment prefix.")
    if not plan_name or not plan_name.endswith(".tfplan"):
        fail("Set PLAN_FILE to a .tfplan path.")
    plan = Path(plan_name).absolute()
    if action == "apply" and yaml_name:
        fail("Apply the reviewed saved plan without YAML_CONFIG.")
    if action == "plan" and not yaml_name:
        fail("Set YAML_CONFIG to a YAML input file.")
    cli_args = sorted(name for name in os.environ if name == "TF_CLI_ARGS" or name.startswith("TF_CLI_ARGS_"))
    if cli_args:
        fail(f"Unset Terraform CLI argument overrides: {', '.join(cli_args)}.")
    terraform = os.environ.get("TF", "terraform")
    if action == "plan":
        automatic = sorted(
            path.name for path in ROOT.iterdir()
            if path.name in ("terraform.tfvars", "terraform.tfvars.json")
            or path.name.endswith((".auto.tfvars", ".auto.tfvars.json"))
        )
        if automatic:
            fail(f"Remove automatic Terraform variable files before YAML planning: {', '.join(automatic)}.")
        source = Path(yaml_name).resolve(strict=True)
        encoded = base64.b64encode(os.fsencode(source)).decode("ascii")
        expression = f'jsonencode(yamldecode(file(base64decode("{encoded}"))))\n'
        with tempfile.TemporaryDirectory(prefix="azure-yaml-console-") as directory:
            result = subprocess.run(
                [terraform, f"-chdir={directory}", "console", "-no-color"],
                input=expression, text=True, capture_output=True, check=True,
            )
        values = json.loads(json.loads(result.stdout))
        if not isinstance(values, dict) or not all(isinstance(key, str) for key in values):
            fail("YAML must contain a mapping of Terraform variable names to values.")
        if values.get("prefix") != prefix:
            fail("YAML prefix must exactly match PREFIX.")
        names = {
            name
            for path in ROOT.glob("*.tf")
            for name in re.findall(r'(?m)^variable\s+"([^"]+)"\s*\{', path.read_text(encoding="utf-8"))
        }
        unknown = sorted(set(values) - names)
        if unknown:
            fail(f"Unknown Terraform input names: {', '.join(unknown)}")
        if plan.exists() or plan.is_symlink():
            fail("PLAN_FILE already exists; choose a new path.")
    elif not plan.is_file() or plan.is_symlink():
        fail("PLAN_FILE must be an existing regular saved plan.")

    workspace = run(terraform, "workspace", "show", capture_output=True, text=True).stdout.strip()
    if workspace != prefix:
        fail(f"Current Terraform workspace must be {prefix!r}; select it explicitly before continuing.")

    if action == "apply":
        saved = run(terraform, "show", "-json", str(plan), capture_output=True, text=True)
        document = json.loads(saved.stdout)
        check_saved_plan(document, prefix)
        run(terraform, "apply", str(plan))
        return

    fd = os.open(plan, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    reserved = os.fstat(fd)
    os.close(fd)
    completed = False
    try:
        with tempfile.TemporaryDirectory(prefix="azure-yaml-input-") as directory:
            variables = Path(directory) / "inputs.tfvars.json"
            fd = os.open(variables, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                json.dump(values, handle)
                handle.write("\n")
            previous_umask = os.umask(0o077)
            try:
                run(terraform, "plan", "-input=false", f"-var-file={variables}", f"-out={plan}")
            finally:
                os.umask(previous_umask)
        completed = True
    finally:
        if not completed:
            try:
                current = plan.lstat()
            except FileNotFoundError:
                pass
            else:
                if current.st_dev == reserved.st_dev and current.st_ino == reserved.st_ino and current.st_size == 0:
                    plan.unlink()


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, json.JSONDecodeError, subprocess.CalledProcessError) as error:
        if isinstance(error, subprocess.CalledProcessError):
            print("ERROR: Terraform command failed.", file=sys.stderr)
        else:
            print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)
