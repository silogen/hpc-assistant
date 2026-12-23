# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# The template is rendered by a shell script and validated by Python. Nothing else connects
# the two, so without this test they can drift apart silently and the first person to find
# out is a user running init for the first time.
#
# This is a contract test: does what the shell writes load as what Python expects. It
# used to assert LUMI's values by name — lumi-allocations, /appl/local/containers,
# small-g — which pinned the hardcoding that put LUMI's paths into every project
# whatever site was asked for. Site-specific values now come from site.conf, so the
# substitutions below are a stand-in site, and what each site actually renders is
# covered by tests/parity.

from __future__ import annotations

from pathlib import Path

import pytest

from hpc_mcp.config import FILE_ACCESS_MODES, load_config

TEMPLATE = (
    Path(__file__).resolve().parents[2] / "setup" / "templates" / "hpc-assistant-local.json"
)

# A stand-in site. The point is that every placeholder is filled and the result loads,
# not that these particular values are anyone's.
SUBSTITUTIONS = {
    "{{HPC_SITE}}": "Testsite",
    "{{REMOTE_HOST}}": "testsite",
    "{{REMOTE_ROOT}}": "/scratch/project_000/work",
    "{{SLURM_ACCOUNT}}": "project_000",
    "{{DEFAULT_PARTITION}}": "gpu",
    "{{GPUS_PER_NODE}}": "1",
    "{{LOCAL_ROOT}}": "/home/me/projects/myapp",
    "{{SSHFS_MOUNTPOINT}}": "/home/me/mnt/testsite",
    "{{READABLE_PATHS}}": '["/opt/site/containers"]',
    "{{LOGIN_COMMANDS}}": '["site-quota"]',
    "{{ENV_PROBES}}": '["ROCM_PATH"]',
    "{{SCHEDULER_BACKEND}}": "slurm",
    "{{SCHEDULER_COMMANDS}}": '["sinfo", "squeue", "sbatch"]',
    "{{TRANSPORT}}": "ssh",
    "{{PREAMBLE_MODULES}}": '["rocm/6.3.4"]',
    "{{PREAMBLE_ENV}}": '{"HTTP_PROXY": "http://proxy:8080"}',
    "{{PREAMBLE_COMMANDS}}": '["source /project/venv/bin/activate"]',
    "{{PREAMBLE_APPLY_TO_SCHEDULER}}": "false",
}


def render(tmp_path: Path, mode: str) -> Path:
    text = TEMPLATE.read_text(encoding="utf-8")
    for placeholder, value in {**SUBSTITUTIONS, "{{FILE_ACCESS_MODE}}": mode}.items():
        text = text.replace(placeholder, value)
    assert "{{" not in text, "a placeholder went unsubstituted"
    path = tmp_path / ".hpc-assistant.json"
    path.write_text(text, encoding="utf-8")
    return path


class TestShippedTemplate:
    def test_the_template_exists_where_the_init_script_looks_for_it(self):
        assert TEMPLATE.is_file()

    @pytest.mark.parametrize("mode", FILE_ACCESS_MODES)
    def test_it_loads_in_every_file_access_mode(self, tmp_path, mode):
        config = load_config(render(tmp_path, mode))
        # Every placeholder reaches the loader as the value the renderer put there.
        # Which values a given site supplies is tests/parity's business.
        assert config.file_access.mode == mode
        assert config.remote.host == "testsite"
        assert config.remote.project_root == "/scratch/project_000/work"
        assert config.slurm.partition == "gpu"
        assert config.slurm.extra_directives == ()
        assert config.login_commands == ("site-quota",)
        assert config.env_probes == ("ROCM_PATH",)
        # Paths outside the project the assistant may read. The site's container images
        # live outside any one project, and a path a skill documents but the config
        # refuses is worse than one that is merely missing.
        assert config.remote.readable_paths == ("/opt/site/containers",)

    def test_the_declared_limits_match_the_template_defaults(
        self, tmp_path
    ):
        limits = load_config(render(tmp_path, "rsync")).limits
        assert limits.max_read_bytes == 262_144
        assert limits.max_output_bytes == 65_536
        assert limits.max_list_entries == 500
        assert limits.max_find_depth == 3
        assert limits.scheduler_min_interval_seconds == 10
        assert limits.await_job_initial_interval_seconds == 10
        assert limits.await_job_max_interval_seconds == 120
        assert limits.command_timeout_seconds == 120

    def test_the_template_declares_no_credentials(self):
        text = TEMPLATE.read_text(encoding="utf-8").lower()
        for term in ("password", "passphrase", "private_key", "identityfile", "token"):
            assert term not in text, f"the template mentions {term}"

    def test_the_template_is_documented_inline(self, tmp_path):
        # Users edit this file by hand, and the _comment keys are how it explains itself.
        # They must survive the loader rather than tripping validation.
        text = TEMPLATE.read_text(encoding="utf-8")
        assert text.count("_comment") >= 5
        load_config(render(tmp_path, "rsync"))

    def test_the_template_points_at_harness_approval(self, tmp_path):
        # Per-call prompts are the agent config, not this file. The comment is how a
        # reader looking here finds the overlay instead of expecting a key the loader
        # would have to ignore.
        text = TEMPLATE.read_text(encoding="utf-8")
        assert "permission.hpc_*" in text
        assert "mcp__hpc__*" in text
        assert "denies edits of this file" in text
        load_config(render(tmp_path, "rsync"))


class TestRenderedFixturesLoad:
    """What the installer actually wrote, loaded by the bridge.

    The contract test above renders the template with a stand-in site. These take the
    real output recorded by tests/parity and feed it to the loader, which is the only
    place the shell renderer and the Python loader meet for the fields added with
    config-driven transport selection.
    """

    FIXTURES = Path(__file__).resolve().parents[2] / "tests" / "parity" / "fixtures"

    def _local_configs(self):
        return sorted(self.FIXTURES.glob("*/installed/.hpc-assistant.json"))

    def test_there_are_local_mode_fixtures_to_check(self):
        assert self._local_configs(), "no rendered local-mode configs recorded"

    def test_every_rendered_config_loads(self, tmp_path):
        for recorded in self._local_configs():
            text = recorded.read_text(encoding="utf-8")
            # Recorded snapshots carry placeholders for machine-specific paths.
            text = text.replace("{{PROJECT_DIR}}", str(tmp_path)).replace(
                "{{HOME}}", str(tmp_path)
            )
            path = tmp_path / ".hpc-assistant.json"
            path.write_text(text, encoding="utf-8")
            config = load_config(path)
            assert config.transport in ("ssh", "local"), recorded
            assert config.scheduler_backend, recorded
            assert config.scheduler_commands, recorded

    def test_the_site_supplies_its_own_paths(self, tmp_path):
        """The defect this replaced: readable_paths, login_commands and env_probes were
        literal LUMI data inside a parameterized template, so every project got LUMI's
        directories whatever site was asked for."""
        for recorded in self._local_configs():
            text = recorded.read_text(encoding="utf-8")
            text = text.replace("{{PROJECT_DIR}}", str(tmp_path)).replace(
                "{{HOME}}", str(tmp_path)
            )
            path = tmp_path / ".hpc-assistant.json"
            path.write_text(text, encoding="utf-8")
            config = load_config(path)
            if config.site.lower() != "lumi":
                assert not any(
                    p.startswith("/appl/local") for p in config.remote.readable_paths
                ), f"{recorded} carries LUMI's readable paths"
                assert not any(
                    c.startswith("lumi-") for c in config.login_commands
                ), f"{recorded} carries LUMI's login commands"
