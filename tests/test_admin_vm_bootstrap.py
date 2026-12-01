"""Offline checks for the Azure admin VM bootstrap and interactive venv."""

import base64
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


def rendered_script(admin_username="cskadmin", dns_toolkit_install_script=""):
    script = TEMPLATE
    for name, value in TOOL_VERSIONS.items():
        script = script.replace("${" + name + "}", value)
    username = base64.b64encode(admin_username.encode()).decode()
    script = script.replace("${admin_username_base64}", username)
    script = script.replace("${dns_toolkit_install_script}", dns_toolkit_install_script)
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
        'apt-get "${APT_OPTIONS[@]}" install -y --no-install-recommends azure-cli',
        "https://awscli.amazonaws.com/awscli-exe-linux-${AWSCLI_ARCH}.zip",
        "aws --version",
        "docker-ce-cli",
        "apt-get \"${APT_OPTIONS[@]}\" install -y --no-install-recommends "
        "podman netavark aardvark-dns uidmap slirp4netns fuse-overlayfs passt",
        "pasta --version",
        "make --version",
        "Acquire::IndexTargets::deb::CNF::DefaultEnabled \"false\";",
        "APT::Update::Error-Mode=any",
        "ansible-core==$ANSIBLE_CORE_VERSION",
        "tofu_${TOFU_VERSION}_linux_${TOFU_ARCH}.zip",
        "/var/log/csk-admin-vm-bootstrap.log",
        'touch "$STATE_DIR/failed"',
        'touch "$STATE_DIR/complete"',
        "cat > /etc/profile.d/csk-venv.sh",
    ):
        assert expected in script
    assert script.count("aws --version") == 1


def test_make_is_installed_and_verified_before_bootstrap_continues():
    script = rendered_script()
    step = script.split('log "=== Install system prerequisites ==="\n', 1)[1].split(
        'log "=== Install Docker ==="', 1
    )[0]
    apt_options = re.search(r"^APT_OPTIONS=\(\n.*?^\)", script, re.M | re.S).group()
    command = f"""
{apt_options}
apt-get() {{
  printf 'APT %s\\n' "$*" >> "$CALLS"
  [[ "$*" != *install* ]] || return "${{APT_EXIT:-0}}"
}}
make() {{
  printf 'MAKE %s\\n' "$*" >> "$CALLS"
  return "${{MAKE_EXIT:-0}}"
}}
{step}
"""

    for apt_exit, make_exit, expected_exit in ((0, 0, 0), (42, 0, 42), (0, 7, 7)):
        with tempfile.TemporaryDirectory() as directory:
            calls = Path(directory) / "calls"
            result = subprocess.run(
                ["bash", "-eu", "-c", command],
                env={
                    **os.environ,
                    "CALLS": str(calls),
                    "APT_EXIT": str(apt_exit),
                    "MAKE_EXIT": str(make_exit),
                },
                capture_output=True,
                text=True,
                timeout=10,
            )
            assert result.returncode == expected_exit, result.stderr
            logged = calls.read_text().splitlines()
            if apt_exit:
                assert len(logged) == 2
            else:
                assert logged[-1] == "MAKE --version"
                assert "make" in logged[1].split()


def test_podman_bootstrap_installs_and_checks_rootless_networking_helper():
    script = rendered_script()
    step = script.split('log "=== Install Podman ==="\n', 1)[1].split(
        '\nADMIN_USER=', 1
    )[0]
    apt_options = re.search(r"^APT_OPTIONS=\(\n.*?^\)", script, re.M | re.S).group()
    command = f"""
{apt_options}
apt-get() {{
  printf 'APT %s\\n' "$*" >> "$CALLS"
  return "${{APT_EXIT:-0}}"
}}
podman() {{ printf 'PODMAN %s\\n' "$*" >> "$CALLS"; }}
pasta() {{
  printf 'PASTA %s\\n' "$*" >> "$CALLS"
  return "${{PASTA_EXIT:-0}}"
}}
{step}
"""

    with tempfile.TemporaryDirectory() as directory:
        calls = Path(directory) / "calls"
        for apt_exit, pasta_exit, expected_exit in ((0, 0, 0), (42, 0, 42), (0, 7, 7)):
            calls.write_text("")
            result = subprocess.run(
                ["bash", "-eu", "-c", command],
                env={
                    **os.environ,
                    "CALLS": str(calls),
                    "APT_EXIT": str(apt_exit),
                    "PASTA_EXIT": str(pasta_exit),
                },
                capture_output=True,
                text=True,
                timeout=10,
            )
            assert result.returncode == expected_exit, result.stderr
            logged = calls.read_text().splitlines()
            assert "passt" in logged[0].split()
            if expected_exit == 0:
                assert logged[1:] == ["PODMAN --version", "PASTA --version"]
            else:
                assert len(logged) == 1 if apt_exit else logged[-1] == "PASTA --version"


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


def test_configured_admin_user_is_used_when_uid_1000_is_reserved():
    username = "azureoperator"
    script = rendered_script(username)
    setup_start = script.index('ADMIN_USER="$(printf')
    setup_end = script.index('\nlog "=== Install Azure CLI ==="', setup_start)
    user_setup = script[setup_start:setup_end]

    prompt_start = script.index("for rc in /etc/skel/.bashrc")
    prompt_end = script.index("\ndone", prompt_start) + len("\ndone")
    prompt_setup = script[prompt_start:prompt_end].replace(
        'for rc in /etc/skel/.bashrc /root/.bashrc "${ADMIN_HOME}/.bashrc"; do',
        'for rc in "$ADMIN_HOME/.bashrc"; do',
    )

    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        home = root / username
        home.mkdir()
        (home / ".bashrc").write_text("")
        calls = root / "getent-calls"
        usermod_calls = root / "usermod-calls"
        getent = root / "getent"
        getent.write_text(
            """#!/bin/sh
printf '%s\\n' "$*" >> "$GETENT_CALLS"
if [ "$1" = passwd ] && [ "$2" = "$EXPECTED_ADMIN_USER" ]; then
  printf '%s:x:1001:1001::%s:/bin/bash\\n' "$2" "$EXPECTED_ADMIN_HOME"
elif [ "$1" = group ] && [ "$2" = podman ]; then
  printf 'podman:x:1002:\\n'
else
  exit 2
fi
"""
        )
        getent.chmod(0o755)
        usermod = root / "usermod"
        usermod.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$USERMOD_CALLS"\n')
        usermod.chmod(0o755)

        subprocess.run(
            ["bash", "-e"],
            input=f'log() {{ :; }}\n{user_setup}\n{prompt_setup}\n',
            text=True,
            check=True,
            env={
                **os.environ,
                "PATH": f"{root}:{os.environ['PATH']}",
                "EXPECTED_ADMIN_USER": username,
                "EXPECTED_ADMIN_HOME": str(home),
                "GETENT_CALLS": str(calls),
                "USERMOD_CALLS": str(usermod_calls),
            },
        )

        assert calls.read_text().splitlines() == [
            f"passwd {username}",
            f"passwd {username}",
            "group podman",
        ]
        assert usermod_calls.read_text().splitlines() == [
            f"-a -G docker {username}",
            f"-a -G podman {username}",
        ]
        assert 'usermod -a -G "$WORKSPACE_GROUP" "$ADMIN_USER"' in script
        assert "# csk-venv prompt" in (home / ".bashrc").read_text()


def test_dns_toolkit_is_bundled_and_counts_toward_custom_data_limit():
    source_directory = ROOT / "scripts/ccf-dns"
    source_files = sorted(source_directory.glob("*.sh"))
    assert {path.name for path in source_files} == {
        "sync-awc-core.sh",
        "sync-awc-data-services.sh",
        "sync-azure-records.sh",
        "sync-route53-records.sh",
        "sync-private-records.sh",
        "sync-public-records.sh",
    }
    install_commands = [
        'log "=== Install Azure DNS toolkit ==="',
        'DNS_TOOLKIT_DIR="/opt/csk-dns-toolkit"',
        'install -d -m 0755 "$DNS_TOOLKIT_DIR"',
    ]
    for index, source in enumerate(source_files):
        relative_path = source.relative_to(source_directory).as_posix()
        destination = f"/opt/csk-dns-toolkit/{relative_path}"
        delimiter = f"CSK_ADMIN_DNS_FILE_{index:02d}_EOF"
        assert delimiter not in source.read_text().splitlines()
        install_commands.extend(
            [
                f"install -d -m 0755 {shlex.quote(str(Path(destination).parent))}",
                f"cat > {shlex.quote(destination)} <<'{delimiter}'",
                source.read_text(),
                delimiter,
                f"chmod {'0755' if source.suffix == '.sh' else '0644'} {shlex.quote(destination)}",
            ]
        )
    install_commands.extend(
        [
            'chown -R "$ADMIN_USER:$WORKSPACE_GROUP" "$DNS_TOOLKIT_DIR"',
            'log "Azure DNS toolkit installed at $DNS_TOOLKIT_DIR"',
        ]
    )
    dns_install_script = "\n".join(install_commands)

    script = rendered_script(dns_toolkit_install_script=dns_install_script)
    subprocess.run(["bash", "-n"], input=script, text=True, check=True)
    assert all(source.read_text() in dns_install_script for source in source_files)
    admin_module = (ROOT / "modules/admin/main.tf").read_text()
    assert 'fileset(\n    local.admin_vm_dns_toolkit_source_directory,\n    "*.sh"' in admin_module
    packaging_block = admin_module.split("admin_vm_dns_toolkit_install_script =", 1)[1].split(
        "admin_vm_bootstrap_script =", 1
    )[0]
    assert 'file("${local.admin_vm_dns_toolkit_source_directory}/${relative_path}")' in packaging_block
    assert "curl" not in packaging_block
    assert "wget" not in packaging_block
    assert "length(base64encode(local.admin_vm_bootstrap_script)) <= 65536" in admin_module
    assert "aws --version >/dev/null" in admin_module
    assert len(base64.b64encode(script.encode())) <= 65536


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
    test_make_is_installed_and_verified_before_bootstrap_continues()
    test_podman_bootstrap_installs_and_checks_rootless_networking_helper()
    test_interactive_shell_activates_shared_venv_without_overriding_existing()
    test_configured_admin_user_is_used_when_uid_1000_is_reserved()
    test_dns_toolkit_is_bundled_and_counts_toward_custom_data_limit()
    test_prompt_prefix_is_added_once()
