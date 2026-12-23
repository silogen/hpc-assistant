# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# The scheduler seam only earns its keep if something other than Slurm can sit in it.
# These use a stand-in backend shaped like spur — the one real second scheduler that
# has been probed — whose distinguishing feature is that it has no dry run at all.

from __future__ import annotations

import pytest

from hpc_mcp.errors import ConfigError
from hpc_mcp.schedulers import KNOWN_SCHEDULERS, SchedulerBackend, build_scheduler
from hpc_mcp.schedulers.slurm import SlurmBackend


class NoDryRunBackend:
    """A scheduler with no equivalent of `sbatch --test-only`, like spur."""

    name = "nodryrun"
    terminal_states = frozenset({"DONE", "FAILED"})
    interactive_only = ()

    def submit_argv(self, script_path, overrides=()):
        return ["qsub", *overrides, script_path]

    def parse_job_id(self, stdout):
        return stdout.strip()

    def preflight_argv(self, script_path, overrides=()):
        return None

    def queue_state_argv(self, job_id):
        return ["qstat", job_id]

    def parse_queue_state(self, stdout):
        return stdout.strip() or None

    def accounting_argv(self, job_id):
        return None  # no accounting database at this site

    def parse_accounting(self, stdout):
        return None

    def cancel_argv(self, job_id):
        return ["qdel", job_id]

    def own_jobs_argv(self, job_format):
        return ["qstat", "-u", "self"]


class TestTheProtocol:
    def test_slurm_satisfies_it(self):
        assert isinstance(SlurmBackend(), SchedulerBackend)

    def test_a_stand_in_satisfies_it(self):
        """If this fails the Protocol has grown a Slurm assumption."""
        assert isinstance(NoDryRunBackend(), SchedulerBackend)


class TestSelection:
    def test_slurm_is_built_by_name(self):
        assert build_scheduler("slurm").name == "slurm"

    def test_an_unknown_name_is_refused(self):
        """Refused rather than defaulted to Slurm: falling back would drive another
        scheduler with Slurm's commands and fail confusingly on the cluster, long
        after the point where the mistake could be explained."""
        with pytest.raises(ConfigError) as caught:
            build_scheduler("carrier-pigeon")
        assert "carrier-pigeon" in str(caught.value)
        assert "scheduler.backend" in str(caught.value), "say where it is declared"

    def test_known_schedulers_is_not_empty(self):
        assert KNOWN_SCHEDULERS


class TestSlurmSpecifics:
    """The parts that are logic rather than values, which is why they are code."""

    def test_a_federated_job_id_keeps_only_the_id(self):
        assert SlurmBackend().parse_job_id("12345;cluster\n") == "12345"

    def test_a_plain_job_id_survives(self):
        assert SlurmBackend().parse_job_id("12345\n") == "12345"

    def test_cancelled_by_someone_reduces_to_the_state(self):
        parsed = SlurmBackend().parse_accounting("CANCELLED by 12345|0:0\n")
        assert parsed == ("CANCELLED", "0:0")

    def test_an_empty_accounting_reply_is_no_answer(self):
        assert SlurmBackend().parse_accounting("\n") is None

    def test_submit_asks_for_a_parsable_id(self):
        assert SlurmBackend().submit_argv("/tmp/j.sbatch") == [
            "sbatch",
            "--parsable",
            "/tmp/j.sbatch",
        ]

    def test_overrides_precede_the_script(self):
        argv = SlurmBackend().submit_argv("/tmp/j.sbatch", ("--time", "10"))
        assert argv.index("--time") < argv.index("/tmp/j.sbatch")


class TestDeclaringWhatIsAbsent:
    def test_no_dry_run_is_declared_not_raised(self):
        """A backend says what it cannot do by returning None. The caller treats that
        as 'cannot answer' — a missing dry run means submit without one."""
        assert NoDryRunBackend().preflight_argv("/tmp/j") is None

    def test_no_accounting_database_is_declared(self):
        assert NoDryRunBackend().accounting_argv("1") is None

    def test_slurm_offers_both(self):
        backend = SlurmBackend()
        assert backend.preflight_argv("/tmp/j") is not None
        assert backend.accounting_argv("1") is not None

    def test_interactive_only_is_the_backend_s_to_name(self):
        """srun and salloc are Slurm's names for commands that hold an allocation.
        Another scheduler has its own, or none."""
        assert SlurmBackend().interactive_only == ("srun", "salloc")
        assert NoDryRunBackend().interactive_only == ()
