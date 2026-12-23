# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT

from __future__ import annotations


class SlurmBackend:
    """Slurm, as every site shipped here runs it."""

    name = "slurm"

    terminal_states = frozenset(
        {
            "BOOT_FAIL",
            "CANCELLED",
            "COMPLETED",
            "DEADLINE",
            "FAILED",
            "NODE_FAIL",
            "OUT_OF_MEMORY",
            "PREEMPTED",
            "REVOKED",
            "SPECIAL_EXIT",
            "TIMEOUT",
        }
    )

    interactive_only = ("srun", "salloc")

    def submit_argv(self, script_path: str, overrides: tuple[str, ...] = ()) -> list[str]:
        return ["sbatch", "--parsable", *overrides, script_path]

    def parse_job_id(self, stdout: str) -> str:
        # --parsable prints "12345" on a single cluster and "12345;cluster" under a
        # federation. Not something a configuration key expresses.
        return stdout.strip().split(";")[0]

    def preflight_argv(
        self, script_path: str, overrides: tuple[str, ...] = ()
    ) -> list[str] | None:
        return ["sbatch", "--test-only", *overrides, script_path]

    def queue_state_argv(self, job_id: str) -> list[str] | None:
        return ["squeue", "-h", "-j", job_id, "-o", "%T"]

    def parse_queue_state(self, stdout: str) -> str | None:
        lines = stdout.strip().splitlines()
        return lines[0].strip() if lines else None

    def accounting_argv(self, job_id: str) -> list[str] | None:
        return ["sacct", "-n", "-P", "-j", job_id, "-o", "State,ExitCode"]

    def parse_accounting(self, stdout: str) -> tuple[str, str | None] | None:
        for line in stdout.splitlines():
            fields = line.split("|")
            if len(fields) >= 2 and fields[0].strip():
                # "CANCELLED by 12345" is a state; keep the first word.
                return fields[0].strip().split()[0], fields[1].strip()
        return None

    def cancel_argv(self, job_id: str) -> list[str]:
        return ["scancel", job_id]

    def own_jobs_argv(self, job_format: str) -> list[str]:
        return ["squeue", "-o", job_format, "--me"]
