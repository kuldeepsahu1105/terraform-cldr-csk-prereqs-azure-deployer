"""Offline checks for the Azure admin VM bootstrap and interactive venv."""

import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile
import venv


ROOT = Path(__file__).resolve().parents[1]
TEMPLATE = (ROOT / "files/admin-vm-bootstrap.sh.tftpl").read_text()
TOOL_VERSIONS = {
    "ansible_core_version": "2.17.8",
    "tofu_version": "1.6.2",
    "oras_version": "1.2.0",
    "kubectl_minor": "1.30",
    "clusterctl_version": "1.9.4",
    "kind_version": "0.26.0",
    "yq_version": "4.44.3",
}


def rendered_script():
    script = TEMPLATE
    for name, value in TOOL_VERSIONS.items():
        script = script.replace("${" + name + "}", value)
    return script.replace("$${", "${")


def extract_heredoc(pattern):
    match = re.search(pattern, TEMPLATE, re.S)
    if not match:
        raise AssertionError(f"Could not find template block matching {pattern!r}")
    return match.group(1).replace("$${", "${")


def test_bootstrap_script_syntax_and_prerequisite_checks():
    script = rendered_script()
    subprocess.run(["bash", "-n"], input=script, text=True, check=True)
    for expected in (
        "https://packages.microsoft.com/repos/azure-cli/",
        "apt-get install -y azure-cli",
        "docker-ce-cli",
        "apt-get install -y podman",
        "ansible-core==$ANSIBLE_CORE_VERSION",
        "tofu_${TOFU_VERSION}_linux_${TOFU_ARCH}.zip",
        "/var/log/csk-admin-vm-bootstrap.log",
        'touch "$STATE_DIR/failed"',
        'touch "$STATE_DIR/complete"',
        "cat > /etc/profile.d/csk-venv.sh",
    ):
        assert expected in script
    assert "aws --version" not in script


def test_interactive_shell_activates_shared_venv_without_overriding_existing():
    profile = extract_heredoc(
        r"cat > /etc/profile\.d/csk-venv\.sh <<'EOF'\n(.*?)\nEOF"
    )
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        environment = root / "csk-venv"
        venv.create(environment)
        hook = root / "csk-venv.sh"
        hook.write_text(profile.replace("/opt/csk-venv", str(environment)))
        command = f". {shlex.quote(str(hook))}; printf 'VENV=%s\\n' \"${{VIRTUAL_ENV:-}}\""

        for interactive, current, expected in (
            (True, "", str(environment)),
            (True, "/already/active", "/already/active"),
            (False, "", ""),
        ):
            result = subprocess.run(
                ["bash", "--noprofile", "--norc", "-ic" if interactive else "-c", command],
                env={**os.environ, "VIRTUAL_ENV": current},
                capture_output=True,
                text=True,
                check=True,
            )
            assert f"VENV={expected}\n" in result.stdout


def test_prompt_prefix_is_added_once():
    prompt = extract_heredoc(r"# csk-venv prompt\n(.*?)\nEOF")
    for environment, ps1, expected in (
        ("/opt/csk-venv", "user@host$ ", "(csk-venv) user@host$ "),
        ("/opt/csk-venv", "(csk-venv) user@host$ ", "(csk-venv) user@host$ "),
        ("", "user@host$ ", "user@host$ "),
    ):
        result = subprocess.run(
            [
                "bash",
                "--noprofile",
                "--norc",
                "-c",
                f"PS1={shlex.quote(ps1)}\n{prompt}\nprintf '%s' \"$PS1\"",
            ],
            env={**os.environ, "VIRTUAL_ENV": environment},
            capture_output=True,
            text=True,
            check=True,
        )
        assert result.stdout == expected


if __name__ == "__main__":
    test_bootstrap_script_syntax_and_prerequisite_checks()
    test_interactive_shell_activates_shared_venv_without_overriding_existing()
    test_prompt_prefix_is_added_once()
