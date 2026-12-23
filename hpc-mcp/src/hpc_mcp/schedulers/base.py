# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# The scheduler seam.
#
# A site declares which scheduler it runs; this is what turns that name into the
# commands the bridge builds and the replies it reads. What belongs here is logic
# rather than values — splitting a job id on a semicolon, reducing "CANCELLED by 12345"
# to its first word — because a configuration key cannot express either.
#
# A backend says what its scheduler *cannot* do by returning None for that operation.
# The caller treats that as "cannot answer" rather than an error: a missing dry run
# means submit without one, and a cluster with no accounting database declares that
# rather than failing. Spur is the evidence this is shaped for — it has no
# `sbatch --test-only` equivalent at all.

from __future__ import annotations

from typing import Protocol, runtime_checkable


@runtime_checkable
class SchedulerBackend(Protocol):
    """Builds each scheduler command and reads its reply."""

    #: The name a site puts in scheduler.backend.
    name: str

    #: States from which a job will not move again. Used to stop polling.
    terminal_states: frozenset[str]

    #: Commands that hold an allocation for as long as they run, so the bridge refuses
    #: them on a login node and does not offer them as tools. A site may still gate
    #: them in its permission rules. This replaces a hardcoded {"srun", "salloc"} in
    #: the policy layer, which was a Slurm-ism sitting in a design meant to de-Slurm.
    interactive_only: tuple[str, ...]

    def submit_argv(self, script_path: str, overrides: tuple[str, ...] = ()) -> list[str]:
        """Submit a batch script."""

    def parse_job_id(self, stdout: str) -> str:
        """Extract the job id from a submission's reply."""

    def preflight_argv(
        self, script_path: str, overrides: tuple[str, ...] = ()
    ) -> list[str] | None:
        """Validate a script without running it, or None if the scheduler cannot."""

    def queue_state_argv(self, job_id: str) -> list[str] | None:
        """Ask the queue about a job, or None if there is no queue to ask."""

    def parse_queue_state(self, stdout: str) -> str | None:
        """Read a state out of the queue's reply."""

    def accounting_argv(self, job_id: str) -> list[str] | None:
        """Ask the accounting database, or None if the site has none."""

    def parse_accounting(self, stdout: str) -> tuple[str, str | None] | None:
        """Read (state, exit_code) out of an accounting reply."""

    def cancel_argv(self, job_id: str) -> list[str]:
        """Cancel a job."""

    def own_jobs_argv(self, job_format: str) -> list[str]:
        """List the caller's own jobs.

        Here because the portable spelling is not available: ["--user", "$USER"] would
        be shlex-quoted into the dispatched script and arrive literal, and the remote
        username is not something the bridge knows — remote.host is an alias and the
        user comes from the caller's ssh config. Slurm's --me solves it; another
        scheduler will need its own answer.
        """
