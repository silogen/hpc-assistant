# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT

from __future__ import annotations

from ..errors import ConfigError
from .base import SchedulerBackend
from .slurm import SlurmBackend

__all__ = ["SchedulerBackend", "SlurmBackend", "build_scheduler", "KNOWN_SCHEDULERS"]

KNOWN_SCHEDULERS = ("slurm",)

_BACKENDS = {"slurm": SlurmBackend}


def build_scheduler(name: str) -> SchedulerBackend:
    """Build the named scheduler backend.

    An unknown name is refused rather than defaulted to Slurm. Falling back would drive
    another scheduler with Slurm's commands and fail confusingly on the cluster, long
    after the point where the mistake could be explained.
    """
    try:
        return _BACKENDS[name]()
    except KeyError:
        raise ConfigError(
            f"unknown scheduler backend {name!r}. Known backends: "
            f"{', '.join(KNOWN_SCHEDULERS)}. A site declares this as "
            f"scheduler.backend in its site.conf."
        ) from None
