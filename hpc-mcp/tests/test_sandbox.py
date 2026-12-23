# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# Sandbox mode (`--local --sandbox --sandbox-backend axis|microsandbox`) prepares a
# project for AXIS or MicroSandbox on macOS or Linux/WSL. There is no OS-based default.
# AXIS policies live in setup/templates/axis-opencode-{macos,linux}*.yaml; MicroSandbox
# gets a Sandboxfile and a host.microsandbox.internal MCP URL. Both share the loopback
# HTTP bridge and token.

from __future__ import annotations

import json
import os
import re
import shutil
import stat
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
CONFIG_SH = REPO / "setup" / "config.sh"
TEMPLATES = REPO / "setup" / "templates"
POLICY = TEMPLATES / "axis-opencode-macos.yaml"
AITTA_POLICY = TEMPLATES / "axis-opencode-macos-aitta.yaml"
CUSTOM_POLICY = TEMPLATES / "axis-opencode-macos-custom.yaml"
LINUX_POLICY = TEMPLATES / "axis-opencode-linux.yaml"
LINUX_AITTA_POLICY = TEMPLATES / "axis-opencode-linux-aitta.yaml"
LINUX_CUSTOM_POLICY = TEMPLATES / "axis-opencode-linux-custom.yaml"
INIT = REPO / "scripts" / "hpc-assistant-init"
ANTHROPIC_MODEL = 'host: "api.anthropic.com"\n          port: 443'

macos_only = pytest.mark.skipif(
    sys.platform != "darwin", reason="macOS AXIS Seatbelt path checks"
)

# On a Windows working tree, core.autocrlf leaves CRLF in shell scripts; WSL bash then
# rejects them. CI runs these on native Linux/macOS checkouts with LF.
unix_bash = pytest.mark.skipif(
    sys.platform == "win32",
    reason="sandbox setup shell tests need a native Unix checkout (LF scripts)",
)


def _bash_uname() -> str:
    return subprocess.run(
        ["bash", "-c", "uname -s"], capture_output=True, text=True, check=False
    ).stdout.strip()


linux_bash = pytest.mark.skipif(
    sys.platform == "win32" or _bash_uname() != "Linux",
    reason="Linux AXIS / MicroSandbox init needs a native Linux bash checkout",
)

AXIS = shutil.which("axis") or str(Path.home() / ".local/bin/axis")
needs_axis = pytest.mark.skipif(not Path(AXIS).exists(), reason="AXIS is not installed")
CUSTOM = ("--inference", "custom-openai", "--api-base", "http://127.0.0.1:8011/v1", "--model", "m")
SANDBOXFILE = TEMPLATES / "microsandbox-Sandboxfile"


def loader_env() -> dict[str, str]:
    """What a spawned `python3` needs to find its own libpython.

    These tests hand each subprocess a minimal environment, which is the point: an
    inherited variable would make a test pass for a reason it does not state. The
    loader path is the exception. actions/setup-python installs a relocatable
    interpreter that resolves libpython through LD_LIBRARY_PATH, so dropping the
    variable makes every spawned python3 exit 127 in CI while passing on a machine
    whose python3 is the system one. tests/parity/parity.py carries these two for
    the same reason, and nothing in the installer reads them.
    """
    return {
        key: os.environ[key]
        for key in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH")
        if key in os.environ
    }


def bash_path(path: Path | str) -> str:
    """Path as bash sees it. On Windows+WSL, map C:\\foo to /mnt/c/foo."""
    text = str(path)
    if sys.platform == "win32" and len(text) >= 2 and text[1] == ":":
        drive = text[0].lower()
        rest = text[2:].replace("\\", "/").lstrip("/")
        return f"/mnt/{drive}/{rest}"
    return text


def axis_validate(policy: Path) -> subprocess.CompletedProcess:
    return subprocess.run([AXIS, "policy", "validate", str(policy)], capture_output=True, text=True)


def call(function: str, *args: str, home: Path, env: dict[str, str] | None = None):
    quoted = " ".join(f"'{bash_path(argument)}'" for argument in args)
    config = bash_path(CONFIG_SH)
    setup = bash_path(REPO / "setup")
    return subprocess.run(
        ["bash", "-c", f"source '{config}' && {function} {quoted}"],
        capture_output=True,
        text=True,
        env={
            "PATH": os.environ["PATH"],
            "HOME": bash_path(home),
            "SETUP_DIR": setup,
            **loader_env(),
            **(env or {}),
        },
    )


def policy_body(path: Path) -> str:
    """The policy itself, without the header comment that names the backend."""
    text = path.read_text(encoding="utf-8")
    return text[text.index("version: 1\n"):]


def policy_endpoints(path: Path = POLICY) -> set[tuple[str, int]]:
    """host:port pairs under network.policies, read the way the template writes them."""
    endpoints, host = set(), None
    for line in path.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if stripped.startswith("- host:"):
            host = json.loads(stripped.split(":", 1)[1].strip())
        elif stripped.startswith("port:") and host is not None:
            endpoints.add((host, int(stripped.split(":", 1)[1])))
            host = None
    return endpoints


def anthropic_opencode(directory: Path) -> Path:
    # Renamed from the site-finished "lumi-opencode-anthropic.json" dev shipped: the
    # restructure moved LUMI's finished files to sites/lumi/ and left the generic,
    # site-neutral anthropic template here under its own name.
    path = directory / "opencode.json"
    shutil.copy(TEMPLATES / "opencode-anthropic.json", path)
    return path


def load_local_mode_template() -> dict:
    """hpc-assistant-local.json, with site-rendered {{PLACEHOLDERS}} as JSON null.

    The restructure parameterized every site-specific value (readable_paths, the
    scheduler, the preamble, ...) that dev's version of this file had hardcoded to
    LUMI's values, so the raw template is no longer valid JSON on its own. Only the
    fields this module checks (file_access.rsync.excludes) hold none of them.
    """
    text = (TEMPLATES / "hpc-assistant-local.json").read_text(encoding="utf-8")
    return json.loads(re.sub(r"\{\{[A-Z_]+\}\}", "null", text))


@pytest.fixture
def home(tmp_path: Path) -> Path:
    path = tmp_path / "home"
    path.mkdir()
    # MicroSandbox setup stages OpenCode from here into ~/.local/share/opencode-bin.
    oc = path / ".opencode" / "bin"
    oc.mkdir(parents=True)
    stub = oc / "opencode"
    stub.write_bytes(b"#!/bin/sh\necho stub-opencode\n")
    stub.chmod(0o755)
    return path


class TestPolicy:
    def test_it_is_complete_as_shipped(self):
        assert "{{" not in POLICY.read_text(encoding="utf-8")

    def test_home_and_volumes_are_denied(self):
        deny = POLICY.read_text(encoding="utf-8").split("  deny:\n")[1].split("\n\n")[0]
        assert '- "~"' in deny
        assert '- "/Volumes"' in deny

    def test_the_network_is_the_model_the_knowledge_base_and_the_bridge(self):
        assert policy_endpoints() == {
            ("api.anthropic.com", 443),
            ("lumi-aif-agents.2.rahtiapp.fi", 443),
            ("127.0.0.1", 8765),
        }

    @unix_bash
    def test_the_bridge_port_is_the_one_init_registers(self, home):
        result = subprocess.run(
            ["bash", "-c", f"source '{bash_path(CONFIG_SH)}' && echo \"$SANDBOX_MCP_PORT\""],
            capture_output=True,
            text=True,
            env={"PATH": os.environ["PATH"], "HOME": bash_path(home), **loader_env()},
        )
        assert result.returncode == 0, result.stderr
        assert ("127.0.0.1", int(result.stdout.strip())) in policy_endpoints()

    @needs_axis
    @pytest.mark.parametrize("policy", [POLICY, AITTA_POLICY], ids=["anthropic", "aitta"])
    def test_axis_accepts_it(self, policy):
        result = axis_validate(policy)
        assert result.returncode == 0, result.stderr


class TestBackendPolicies:
    # AXIS policies cannot include one another, so each backend's is a full copy. The
    # copies must not drift: only the model endpoint may differ.
    @pytest.mark.parametrize(
        ("base", "aitta", "custom"),
        [
            (POLICY, AITTA_POLICY, CUSTOM_POLICY),
            (LINUX_POLICY, LINUX_AITTA_POLICY, LINUX_CUSTOM_POLICY),
        ],
        ids=["macos", "linux"],
    )
    def test_aitta_differs_only_in_the_model_endpoint(self, base, aitta, custom):
        assert policy_body(aitta) == policy_body(base).replace(
            ANTHROPIC_MODEL, 'host: "aitta-api.csc.fi"\n          port: 443'
        )

    @pytest.mark.parametrize(
        ("base", "custom"),
        [(POLICY, CUSTOM_POLICY), (LINUX_POLICY, LINUX_CUSTOM_POLICY)],
        ids=["macos", "linux"],
    )
    def test_the_custom_template_differs_only_in_the_model_endpoint(self, base, custom):
        assert policy_body(custom) == policy_body(base).replace(
            ANTHROPIC_MODEL, 'host: "{{CUSTOM_HOST}}"\n          port: {{CUSTOM_PORT}}'
        )

    def test_the_aitta_policy_is_complete_as_shipped(self):
        assert "{{" not in AITTA_POLICY.read_text(encoding="utf-8")
        assert ("aitta-api.csc.fi", 443) in policy_endpoints(AITTA_POLICY)
        assert "{{" not in LINUX_AITTA_POLICY.read_text(encoding="utf-8")
        assert ("aitta-api.csc.fi", 443) in policy_endpoints(LINUX_AITTA_POLICY)

    @pytest.mark.parametrize("custom", [CUSTOM_POLICY, LINUX_CUSTOM_POLICY], ids=["macos", "linux"])
    def test_each_placeholder_appears_once(self, custom):
        # Setup fills in the first occurrence; a second, say in a comment, would stay.
        text = custom.read_text(encoding="utf-8")
        assert text.count("{{CUSTOM_HOST}}") == 1
        assert text.count("{{CUSTOM_PORT}}") == 1
        assert text.count("{{") == 2

    def test_linux_policy_has_no_macos_only_settings(self):
        # Comments warn about these settings by name; only live policy lines count.
        text = "\n".join(
            line
            for line in LINUX_POLICY.read_text(encoding="utf-8").splitlines()
            if not line.lstrip().startswith("#")
        )
        assert "restrict_system_services" not in text
        assert "/Volumes" not in text
        assert '"~/.ssh"' in text
        assert '"~/.opencode/bin"' in text
        # MXC cannot deny a path inside the workspace allow (Seatbelt on macOS can).
        assert "{workspace}/sync-to-remote.sh" not in text
        assert "{workspace}/" not in text.split("deny:", 1)[-1]


@unix_bash
class TestCustomEndpoint:
    @pytest.mark.parametrize(
        ("url", "endpoint"),
        [
            ("http://127.0.0.1:8011/v1", "127.0.0.1 8011"),
            ("https://llm.example.org/v1", "llm.example.org 443"),
            ("http://localhost/v1", "localhost 80"),
            ("http://[::1]:8000/v1", "::1 8000"),
        ],
    )
    def test_the_host_and_port_come_from_the_url(self, home, url, endpoint):
        result = call("sandbox_custom_endpoint", url, home=home)
        assert result.returncode == 0, result.stderr
        assert result.stdout.strip() == endpoint

    @pytest.mark.parametrize(
        "url",
        ["localhost:8000/v1", "ftp://example.org/v1", "http:///v1", "http://example.org:99999/v1"],
    )
    def test_a_url_that_cannot_go_into_the_policy_is_refused(self, home, url):
        result = call("sandbox_custom_endpoint", url, home=home)
        assert result.returncode != 0
        assert "--api-base must be" in result.stderr

    def test_the_filled_policy_differs_from_the_template_only_in_the_endpoint(
        self, tmp_path, home
    ):
        dest = tmp_path / "policies" / "app.yaml"
        result = call(
            "render_custom_sandbox_policy", "https://llm.example.org:8443/v1", str(dest), home=home
        )
        assert result.returncode == 0, result.stderr
        template = LINUX_CUSTOM_POLICY if _bash_uname() == "Linux" else CUSTOM_POLICY
        assert policy_body(dest) == policy_body(template).replace(
            "{{CUSTOM_HOST}}", "llm.example.org"
        ).replace("{{CUSTOM_PORT}}", "8443")

    @needs_axis
    def test_axis_accepts_a_filled_policy(self, tmp_path, home):
        dest = tmp_path / "app.yaml"
        call("render_custom_sandbox_policy", "http://127.0.0.1:8011/v1", str(dest), home=home)
        result = axis_validate(dest)
        assert result.returncode == 0, result.stderr


@unix_bash
class TestRegistration:
    def test_sandbox_mode_registers_the_bridge_by_url(self, tmp_path, home):
        # LUMI's own finished file, not the generic template: this also checks that
        # registering the sandbox bridge adds to an existing mcp dict rather than
        # replacing it, and the site file is where a real pre-existing entry lives.
        opencode = tmp_path / "opencode.json"
        shutil.copy(REPO / "sites" / "lumi" / "opencode-anthropic.json", opencode)
        result = call(
            "register_hpc_mcp_server", str(tmp_path), "opencode",
            home=home, env={"SANDBOX_MODE": "true", "SANDBOX_BACKEND": "axis"},
        )
        assert result.returncode == 0, result.stderr
        mcp = json.loads(opencode.read_text(encoding="utf-8"))["mcp"]
        assert mcp["hpc"] == {
            "type": "remote",
            "url": "http://127.0.0.1:8765/mcp",
            # Referenced, not copied: the token stays in one file the bridge also reads.
            # Not a bearer token, which the AXIS proxy blocks as a leaked credential.
            "headers": {"X-HPC-MCP-Token": "{file:.hpc-assistant/mcp-token}"},
            "oauth": False,
            "enabled": True,
        }
        assert mcp["lumi-aif"]["type"] == "remote"

    def test_microsandbox_project_config_stays_on_loopback(self, tmp_path, home):
        # Host OpenCode (no msb) must keep working; guest overrides via opencode-guest/.
        opencode = anthropic_opencode(tmp_path)
        result = call(
            "register_hpc_mcp_server", str(tmp_path), "opencode",
            home=home,
            env={"SANDBOX_MODE": "true", "SANDBOX_BACKEND": "microsandbox"},
        )
        assert result.returncode == 0, result.stderr
        hpc = json.loads(opencode.read_text(encoding="utf-8"))["mcp"]["hpc"]
        assert hpc["url"] == "http://127.0.0.1:8765/mcp"
        assert hpc["headers"] == {"X-HPC-MCP-Token": "{file:.hpc-assistant/mcp-token}"}

    def test_local_mode_still_registers_a_command(self, tmp_path, home):
        opencode = anthropic_opencode(tmp_path)
        result = call(
            "register_hpc_mcp_server", str(tmp_path), "opencode",
            home=home, env={"HPC_MCP_COMMAND": "/bin/echo"},
        )
        assert result.returncode == 0, result.stderr
        hpc = json.loads(opencode.read_text(encoding="utf-8"))["mcp"]["hpc"]
        assert hpc["type"] == "local"
        assert hpc["command"] == ["/bin/echo", "--config", f"{tmp_path}/.hpc-assistant.json"]


@unix_bash
class TestPreparation:
    def test_a_token_a_home_and_a_gitignore_are_created(self, tmp_path, home):
        result = call("prepare_sandbox_project", str(tmp_path), home=home)
        assert result.returncode == 0, result.stderr
        state = tmp_path / ".hpc-assistant"
        token = state / "mcp-token"
        assert len(token.read_text(encoding="utf-8").strip()) >= 32
        assert stat.S_IMODE(token.stat().st_mode) == 0o600
        assert stat.S_IMODE((state / "home").stat().st_mode) == 0o700
        # The login OpenCode keeps in the project holds the API key.
        assert (state / ".gitignore").read_text(encoding="utf-8") == "*\n"
        assert not (tmp_path / "Sandboxfile").exists()

    def test_microsandbox_writes_a_sandboxfile(self, tmp_path, home):
        result = call(
            "prepare_sandbox_project",
            str(tmp_path),
            home=home,
            env={"SANDBOX_BACKEND": "microsandbox"},
        )
        assert result.returncode == 0, result.stderr
        written = (tmp_path / "Sandboxfile").read_text(encoding="utf-8")
        assert written == SANDBOXFILE.read_text(encoding="utf-8")
        assert "network: public" in written
        # Comments may explain what is absent; the checks below are about live config only.
        config = "\n".join(
            line for line in written.splitlines() if not line.lstrip().startswith("#")
        )
        assert "name:" not in config  # project-only; rejected by msb run --conf
        assert "OPENCODE_CONFIG_CONTENT" in config
        assert "OPENCODE_CONFIG_DIR" not in config  # caused TUI 500 + ignored project mcp URL
        assert "host.microsandbox.internal" in written
        assert "scripts:" in written
        assert "copy_file:" in written
        assert ".local/share/opencode-bin/opencode" in written
        assert ".opencode/bin:/opt/opencode" not in written
        # Required ${ANTHROPIC_API_KEY} in YAML breaks msb when unset; helper passes -e.
        assert "ANTHROPIC_API_KEY:" not in config
        staged = home / ".local" / "share" / "opencode-bin" / "opencode"
        assert staged.is_file()
        assert staged.stat().st_mode & 0o111

    def test_microsandbox_writes_a_guest_mcp_overlay(self, tmp_path, home):
        result = call(
            "prepare_sandbox_project",
            str(tmp_path),
            home=home,
            env={"SANDBOX_BACKEND": "microsandbox"},
        )
        assert result.returncode == 0, result.stderr
        guest = json.loads(
            (tmp_path / ".hpc-assistant" / "opencode-guest" / "opencode.json").read_text(
                encoding="utf-8"
            )
        )
        assert guest["mcp"]["hpc"]["url"] == "http://host.microsandbox.internal:8765/mcp"
        assert guest["mcp"]["hpc"]["headers"]["X-HPC-MCP-Token"] == (
            "{file:/workspace/.hpc-assistant/mcp-token}"
        )

    def test_an_existing_token_is_kept(self, tmp_path, home):
        call("prepare_sandbox_project", str(tmp_path), home=home)
        token = tmp_path / ".hpc-assistant" / "mcp-token"
        first = token.read_text(encoding="utf-8")
        call("prepare_sandbox_project", str(tmp_path), home=home)
        assert token.read_text(encoding="utf-8") == first

    def test_the_git_identity_comes_along(self, tmp_path, home):
        (home / ".gitconfig").write_text(
            "[user]\n\tname = Ada\n\temail = ada@example.org\n[commit]\n\tgpgsign = true\n",
            encoding="utf-8",
        )
        call("prepare_sandbox_project", str(tmp_path), home=home)
        copied = (tmp_path / ".hpc-assistant" / "home" / ".gitconfig").read_text(encoding="utf-8")
        assert "Ada" in copied and "ada@example.org" in copied
        # Signing needs a key from ~/.ssh, which the sandbox cannot read.
        assert "gpgsign" not in copied

    def test_a_provider_key_from_a_variable_comes_from_a_file(self, tmp_path, home):
        opencode = tmp_path / "opencode.json"
        shutil.copy(TEMPLATES / "opencode-aitta.json", opencode)
        (tmp_path / ".hpc-assistant").mkdir()
        result = call("use_sandbox_api_key_file", str(tmp_path), home=home)
        assert result.returncode == 0, result.stderr
        options = json.loads(opencode.read_text(encoding="utf-8"))["provider"]["aitta"]["options"]
        # AXIS drops AITTA_TOKEN from the sandbox's environment.
        assert options["apiKey"] == "{file:.hpc-assistant/api-key}"
        key = tmp_path / ".hpc-assistant" / "api-key"
        assert key.read_text(encoding="utf-8") == ""
        assert stat.S_IMODE(key.stat().st_mode) == 0o600

    def test_an_existing_key_is_kept(self, tmp_path, home):
        shutil.copy(TEMPLATES / "opencode-aitta.json", tmp_path / "opencode.json")
        key = tmp_path / ".hpc-assistant" / "api-key"
        key.parent.mkdir()
        key.write_text("secret", encoding="utf-8")
        call("use_sandbox_api_key_file", str(tmp_path), home=home)
        assert key.read_text(encoding="utf-8") == "secret"


def _stub_sandbox_bins(home: Path) -> str:
    """Prepend a bin dir with stub axis/msb so probe-and-gate passes in tests."""
    bindir = home / "sandbox-bins"
    bindir.mkdir(exist_ok=True)
    for name in ("axis", "msb"):
        stub = bindir / name
        if not stub.exists():
            stub.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            stub.chmod(0o755)
    return f"{bash_path(bindir)}{os.pathsep}{os.environ['PATH']}"


def run_init(project: Path, home: Path, *extra: str, env: dict[str, str] | None = None):
    merged = {
        "PATH": _stub_sandbox_bins(home),
        "HOME": bash_path(home),
        "HPC_MCP_COMMAND": "/bin/echo",
        "HPC_ASSISTANT_ROOT": bash_path(REPO),
        # Drop inherited SANDBOX_BACKEND so selection tests are deterministic.
        "SANDBOX_BACKEND": "",
        **loader_env(),
    }
    if env:
        merged.update(env)
    # --remote-host lumi names only the SSH alias for local mode; it does not select a
    # site, so this still resolves to the default site (lumi), whose site.conf declares
    # aitta. Tests written against "the" policy mean the generic, no-backend one, so
    # anthropic is pinned here unless a test asks for something else.
    inference = () if "--inference" in extra else ("--inference", "anthropic")
    return subprocess.run(
        [
            "bash", bash_path(INIT), "--local", *extra, *inference,
            "--remote-host", "lumi",
            "--remote-root", "/scratch/project_465000000/me/app",
            "--account", "project_465000000", "--no-save-config", "-d", bash_path(project),
        ],
        capture_output=True,
        text=True,
        env={k: v for k, v in merged.items() if v is not None},
    )


@unix_bash
class TestInitCommon:
    def test_sandbox_mode_needs_local_mode(self, tmp_path, home):
        project = tmp_path / "app"
        project.mkdir()
        result = subprocess.run(
            [
                "bash", bash_path(INIT), "--sandbox", "--sandbox-backend", "axis",
                "--no-save-config", "-d", bash_path(project),
            ],
            capture_output=True,
            text=True,
            env={
                "PATH": _stub_sandbox_bins(home),
                "HOME": bash_path(home),
                "HPC_ASSISTANT_ROOT": bash_path(REPO),
                "SANDBOX_BACKEND": "",
                **loader_env(),
            },
        )
        assert result.returncode != 0
        assert "--sandbox requires --local" in result.stderr

    def test_sandbox_without_backend_fails(self, tmp_path, home):
        project = tmp_path / "app"
        project.mkdir()
        result = run_init(project, home, "--sandbox", env={"SANDBOX_BACKEND": ""})
        assert result.returncode != 0
        assert "--sandbox-backend" in result.stderr
        assert "no OS-based default" in result.stderr

    def test_cli_backend_wins_over_env(self, tmp_path, home):
        project = tmp_path / "app"
        project.mkdir()
        result = run_init(
            project,
            home,
            "--sandbox",
            "--sandbox-backend",
            "microsandbox",
            env={"SANDBOX_BACKEND": "axis"},
        )
        assert result.returncode == 0, result.stderr + result.stdout
        assert "msb-sandbox" in result.stdout
        assert "axis run" not in result.stdout
        assert (project / "Sandboxfile").is_file()

    def test_env_backend_is_accepted_without_flag(self, tmp_path, home):
        project = tmp_path / "app"
        project.mkdir()
        result = run_init(
            project, home, "--sandbox", env={"SANDBOX_BACKEND": "microsandbox"}
        )
        assert result.returncode == 0, result.stderr + result.stdout
        assert "msb-sandbox" in result.stdout

    def test_unknown_backend_is_refused(self, tmp_path, home):
        project = tmp_path / "app"
        project.mkdir()
        result = run_init(project, home, "--sandbox", "--sandbox-backend", "docker")
        assert result.returncode != 0
        assert "unknown --sandbox-backend" in result.stderr

    def test_missing_chosen_binary_fails(self, tmp_path, home):
        project = tmp_path / "app"
        project.mkdir()
        empty = home / "empty-bin"
        empty.mkdir()
        # Keep /usr/bin so env/bash still resolve; only sandbox stubs are absent.
        result = run_init(
            project,
            home,
            "--sandbox",
            "--sandbox-backend",
            "microsandbox",
            env={"PATH": f"{bash_path(empty)}:/usr/bin:/bin", "SANDBOX_BACKEND": "",
                 **loader_env()},
        )
        assert result.returncode != 0
        assert "msb on PATH" in result.stderr

    def test_force_backend_switch_leaves_other_artifacts(self, tmp_path, home):
        project = tmp_path / "app"
        project.mkdir()
        first = run_init(project, home, "--sandbox", "--sandbox-backend", "microsandbox")
        assert first.returncode == 0, first.stderr + first.stdout
        sandboxfile = (project / "Sandboxfile").read_text(encoding="utf-8")
        second = run_init(
            project, home, "--sandbox", "--sandbox-backend", "axis", "--force"
        )
        assert second.returncode == 0, second.stderr + second.stdout
        assert (project / "Sandboxfile").read_text(encoding="utf-8") == sandboxfile
        assert "axis-sandbox" in second.stdout
        assert "msb-sandbox" not in second.stdout


@macos_only
class TestInitAxis:
    def test_a_project_inside_home_is_refused(self, home):
        project = home / "projects" / "app"
        project.mkdir(parents=True)
        result = run_init(project, home, "--sandbox", "--sandbox-backend", "axis")
        assert result.returncode != 0
        assert "outside your home directory" in result.stderr
        assert not (project / "opencode.json").exists()

    def test_a_project_outside_home_comes_out_ready(self, tmp_path, home):
        project = tmp_path / "outside" / "app"
        project.mkdir(parents=True)
        result = run_init(project, home, "--sandbox", "--sandbox-backend", "axis")
        assert result.returncode == 0, result.stderr
        hpc = json.loads((project / "opencode.json").read_text(encoding="utf-8"))["mcp"]["hpc"]
        assert hpc["url"] == "http://127.0.0.1:8765/mcp"
        assert (project / ".hpc-assistant" / "mcp-token").is_file()
        assert (project / ".hpc-assistant" / "home").is_dir()
        agents = (project / "AGENTS.md").read_text(encoding="utf-8")
        assert "## Sandboxed Session" in agents
        assert "AXIS sandbox" in agents
        assert "axis-sandbox" in result.stdout
        assert "msb-sandbox" not in result.stdout
        assert (project / ".hpc-assistant" / "axis-policy").read_text(encoding="utf-8").strip() == str(
            POLICY
        )
        # The Anthropic key is kept by `opencode auth login`.
        assert not (project / ".hpc-assistant" / "api-key").exists()

    def test_aitta_gets_its_policy_and_a_key_file(self, tmp_path, home):
        project = tmp_path / "outside" / "app"
        project.mkdir(parents=True)
        result = run_init(
            project, home, "--sandbox", "--sandbox-backend", "axis", "--inference", "aitta"
        )
        assert result.returncode == 0, result.stderr
        assert "axis-sandbox" in result.stdout
        assert (project / ".hpc-assistant" / "axis-policy").read_text(encoding="utf-8").strip() == str(
            AITTA_POLICY
        )
        provider = json.loads((project / "opencode.json").read_text(encoding="utf-8"))["provider"]
        assert provider["aitta"]["options"]["apiKey"] == "{file:.hpc-assistant/api-key}"
        assert (project / ".hpc-assistant" / "api-key").is_file()

    def test_a_custom_endpoint_gets_a_policy_outside_the_project(self, tmp_path, home):
        project = tmp_path / "outside" / "app"
        project.mkdir(parents=True)
        result = run_init(project, home, "--sandbox", "--sandbox-backend", "axis", *CUSTOM)
        assert result.returncode == 0, result.stderr
        policies = list((home / ".config" / "hpc-assistant" / "sandbox").glob("app-*.yaml"))
        assert len(policies) == 1
        assert ("127.0.0.1", 8011) in policy_endpoints(policies[0])
        assert "axis-sandbox" in result.stdout
        assert (project / ".hpc-assistant" / "axis-policy").read_text(encoding="utf-8").strip() == str(
            policies[0]
        )
        provider = json.loads((project / "opencode.json").read_text(encoding="utf-8"))["provider"]
        assert provider["custom"]["options"]["apiKey"] == "{file:.hpc-assistant/api-key}"

    def test_a_bad_custom_endpoint_is_refused_before_anything_is_written(self, tmp_path, home):
        project = tmp_path / "outside" / "app"
        project.mkdir(parents=True)
        result = run_init(
            project, home, "--sandbox", "--sandbox-backend", "axis",
            "--inference", "custom-openai", "--api-base", "localhost:8011/v1", "--model", "m",
        )
        assert result.returncode != 0
        assert "--api-base must be" in result.stderr
        assert not any(project.iterdir())

    @pytest.mark.parametrize(
        "backend", [(), ("--inference", "aitta"), CUSTOM], ids=["anthropic", "aitta", "custom"]
    )
    def test_running_it_again_changes_nothing(self, tmp_path, home, backend):
        project = tmp_path / "outside" / "app"
        project.mkdir(parents=True)
        run_init(project, home, "--sandbox", "--sandbox-backend", "axis", *backend)
        names = ("opencode.json", "AGENTS.md", ".hpc-assistant/mcp-token", ".hpc-assistant/api-key")
        files = [project / name for name in names] + list(home.rglob("*.yaml"))
        before = {path: path.read_text(encoding="utf-8") for path in files if path.exists()}
        run_init(project, home, "--sandbox", "--sandbox-backend", "axis", *backend)
        for path, text in before.items():
            assert path.read_text(encoding="utf-8") == text, path


@linux_bash
class TestInitAxisLinux:
    def test_a_project_comes_out_ready_with_linux_policy(self, tmp_path, home):
        project = tmp_path / "app"
        project.mkdir()
        result = run_init(project, home, "--sandbox", "--sandbox-backend", "axis")
        assert result.returncode == 0, result.stderr + result.stdout
        assert "axis-sandbox" in result.stdout
        assert "msb-sandbox" not in result.stdout
        assert not (project / "Sandboxfile").exists()
        assert (project / ".hpc-assistant" / "axis-policy").read_text(encoding="utf-8").strip() == str(
            LINUX_POLICY
        )
        agents = (project / "AGENTS.md").read_text(encoding="utf-8")
        assert "AXIS sandbox" in agents

    def test_a_project_inside_home_is_allowed(self, home):
        # Linux AXIS uses an allowlist; Seatbelt home denial is macOS-only.
        project = home / "projects" / "app"
        project.mkdir(parents=True)
        result = run_init(project, home, "--sandbox", "--sandbox-backend", "axis")
        assert result.returncode == 0, result.stderr + result.stdout
        assert "axis-sandbox" in result.stdout


@linux_bash
class TestInitMicrosandbox:
    def test_a_project_comes_out_ready(self, tmp_path, home):
        project = tmp_path / "app"
        project.mkdir()
        result = run_init(project, home, "--sandbox", "--sandbox-backend", "microsandbox")
        assert result.returncode == 0, result.stderr + result.stdout
        hpc = json.loads((project / "opencode.json").read_text(encoding="utf-8"))["mcp"]["hpc"]
        assert hpc["url"] == "http://127.0.0.1:8765/mcp"
        assert hpc["headers"]["X-HPC-MCP-Token"] == "{file:.hpc-assistant/mcp-token}"
        assert (project / ".hpc-assistant" / "mcp-token").is_file()
        assert (project / ".hpc-assistant" / "home").is_dir()
        assert (project / "Sandboxfile").read_text(encoding="utf-8") == SANDBOXFILE.read_text(
            encoding="utf-8"
        )
        guest = json.loads(
            (project / ".hpc-assistant" / "opencode-guest" / "opencode.json").read_text(
                encoding="utf-8"
            )
        )
        assert guest["mcp"]["hpc"]["url"] == "http://host.microsandbox.internal:8765/mcp"
        assert guest["mcp"]["hpc"]["headers"]["X-HPC-MCP-Token"] == (
            "{file:/workspace/.hpc-assistant/mcp-token}"
        )
        assert "OPENCODE_CONFIG_CONTENT" in (project / "Sandboxfile").read_text(encoding="utf-8")
        assert "{file:/workspace/.hpc-assistant/mcp-token}" in (
            project / "Sandboxfile"
        ).read_text(encoding="utf-8")
        agents = (project / "AGENTS.md").read_text(encoding="utf-8")
        assert "## Sandboxed Session" in agents
        assert "MicroSandbox" in agents
        assert "hpc-mcp-sandbox &" in result.stdout
        assert "msb-sandbox" in result.stdout
        assert "axis run" not in result.stdout

    def test_aitta_gets_a_key_file_without_an_axis_policy(self, tmp_path, home):
        project = tmp_path / "app"
        project.mkdir()
        result = run_init(
            project, home, "--sandbox", "--sandbox-backend", "microsandbox",
            "--inference", "aitta",
        )
        assert result.returncode == 0, result.stderr + result.stdout
        provider = json.loads((project / "opencode.json").read_text(encoding="utf-8"))["provider"]
        assert provider["aitta"]["options"]["apiKey"] == "{file:.hpc-assistant/api-key}"
        assert (project / ".hpc-assistant" / "api-key").is_file()
        assert not list((home / ".config" / "hpc-assistant" / "sandbox").glob("*.yaml"))

    def test_a_project_inside_home_is_allowed(self, home):
        # MicroSandbox does not deny ~ the way AXIS Seatbelt does.
        project = home / "projects" / "app"
        project.mkdir(parents=True)
        result = run_init(project, home, "--sandbox", "--sandbox-backend", "microsandbox")
        assert result.returncode == 0, result.stderr + result.stdout
        assert (project / "Sandboxfile").is_file()


BRIDGE_LAUNCHER = REPO / "scripts" / "hpc-mcp-sandbox"
LOCAL_SETUP = REPO / "scripts" / "hpc-assistant-local-setup"


def fake_bridge(path: Path, name: str) -> Path:
    """An hpc-mcp stand-in that reports which copy ran."""
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(f"#!/bin/sh\necho ran:{name}\n", encoding="utf-8")
    path.chmod(0o755)
    return path


@unix_bash
class TestBridgeLauncher:
    @pytest.fixture
    def project(self, tmp_path: Path) -> Path:
        project = tmp_path / "project"
        (project / ".hpc-assistant").mkdir(parents=True)
        (project / ".hpc-assistant.json").write_text("{}", encoding="utf-8")
        (project / ".hpc-assistant" / "mcp-token").write_text("t" * 43, encoding="utf-8")
        return project

    def launch(self, launcher: Path, project: Path, home: Path, **env: str):
        return subprocess.run(
            ["bash", str(launcher), "-C", str(project), "--foreground"],
            capture_output=True,
            text=True,
            check=False,
            env={"PATH": "/usr/bin:/bin", "HOME": str(home), **loader_env(), **env},
        )

    def install(self, tmp_path: Path) -> tuple[Path, Path]:
        """A venv with its own bridge, and a launcher linked onto PATH as setup does."""
        venv = tmp_path / "custom-venv"
        fake_bridge(venv / "bin" / "hpc-mcp", "custom-venv")
        launcher = venv / "bin" / "hpc-mcp-sandbox"
        shutil.copy(BRIDGE_LAUNCHER, launcher)
        link = tmp_path / "bin" / "hpc-mcp-sandbox"
        link.parent.mkdir()
        link.symlink_to(launcher)
        return launcher, link

    def test_it_uses_the_bridge_of_the_venv_that_installed_it(self, tmp_path, home, project):
        # An older install at the default location must not win over the venv the
        # launcher was installed into.
        fake_bridge(home / ".local/share/hpc-assistant/venv/bin/hpc-mcp", "default-venv")
        _, link = self.install(tmp_path)
        result = self.launch(link, project, home)
        assert result.returncode == 0, result.stderr
        assert "ran:custom-venv" in result.stdout

    def test_an_explicit_command_still_wins(self, tmp_path, home, project):
        _, link = self.install(tmp_path)
        explicit = fake_bridge(tmp_path / "explicit" / "hpc-mcp", "explicit")
        result = self.launch(link, project, home, HPC_MCP_COMMAND=str(explicit))
        assert "ran:explicit" in result.stdout

    def test_it_falls_back_to_the_default_venv(self, tmp_path, home, project):
        # Run from the source tree, where there is no hpc-mcp beside the script.
        fake_bridge(home / ".local/share/hpc-assistant/venv/bin/hpc-mcp", "default-venv")
        result = self.launch(BRIDGE_LAUNCHER, project, home)
        assert "ran:default-venv" in result.stdout

    def test_it_says_so_when_there_is_no_bridge(self, tmp_path, home, project):
        result = self.launch(BRIDGE_LAUNCHER, project, home)
        assert result.returncode != 0
        assert "hpc-mcp not found" in result.stderr


class TestSandboxHelpers:
    def test_the_scripts_are_executable_in_git(self):
        for name in ("hpc-mcp-sandbox", "msb-sandbox", "axis-sandbox"):
            mode = (REPO / "scripts" / name).stat().st_mode
            # Windows checkouts may lack +x in the index; still require the file to exist.
            assert (REPO / "scripts" / name).is_file(), name
            if sys.platform != "win32":
                assert mode & stat.S_IXUSR, name

    def test_sandbox_helpers_are_installed_together(self):
        # Backend is chosen at init time; setup installs all session helpers.
        text = LOCAL_SETUP.read_text(encoding="utf-8")
        assert "SANDBOX_HELPERS=(hpc-mcp-sandbox msb-sandbox axis-sandbox)" in text
        # The hpc-mcp link stays opt-in (--link), also in sandbox mode.
        sandbox_block = text.split('*" --sandbox "*)', 1)[1].split("esac", 1)[0]
        assert 'ln -sf "$HPC_MCP_BIN"' not in sandbox_block


class TestExcludes:
    def test_the_axis_profile_is_never_pushed_to_the_cluster(self):
        # AXIS writes .axis-sandbox.sb into the project. The two exclude lists are kept in
        # step by hand, so both are checked.
        sync = (TEMPLATES / "sync-to-remote.sh").read_text(encoding="utf-8")
        assert '".axis-sandbox.sb"' in sync
        local = load_local_mode_template()
        assert ".axis-sandbox.sb" in local["file_access"]["rsync"]["excludes"]
