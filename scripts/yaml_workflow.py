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
    terraform = os.environ.get("TF", "terraform")
    if action == "plan":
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
        if document.get("variables", {}).get("prefix", {}).get("value") != prefix:
            fail("Saved plan prefix does not match PREFIX.")
        run(terraform, "apply", str(plan))
        return

    fd = os.open(plan, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    os.close(fd)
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


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, json.JSONDecodeError, subprocess.CalledProcessError) as error:
        if isinstance(error, subprocess.CalledProcessError):
            print("ERROR: Terraform command failed.", file=sys.stderr)
        else:
            print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)
