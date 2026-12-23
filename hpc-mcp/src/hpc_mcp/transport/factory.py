# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# Choosing a transport.
#
# Three call sites used to construct SSHTransport(config.remote.host) literally, which
# made SSH the only reachable placement regardless of what a site declared. Placement
# was a command-line flag; it is a property of the cluster — not every centre permits an
# agent reaching in from a laptop, and the one that does may offer an API rather than a
# shell.
#
# An unknown name is refused rather than defaulted to SSH, for the same reason an
# unknown scheduler is refused: a wrong default fails confusingly against a real
# cluster instead of clearly at load.

from __future__ import annotations

from ..config import KNOWN_TRANSPORTS
from ..errors import ConfigError
from .base import Transport
from .local import LocalTransport
from .ssh import SSHTransport, validate_host_alias

__all__ = ["build_transport", "KNOWN_TRANSPORTS"]


def build_transport(name: str, *, host: str | None = None) -> Transport:
    """Build the named transport.

    Args:
        name: "ssh" or "local", from the site's local_mode.transport.
        host: SSH host alias. Required by "ssh", ignored by "local".
    """
    if name == "ssh":
        if not host:
            raise ConfigError(
                "transport 'ssh' needs remote.host, an alias from your ~/.ssh/config."
            )
        validate_host_alias(host)
        return SSHTransport(host)

    if name == "local":
        # The agent is already on a cluster node, so there is no hop. Everything above
        # the transport — the tools, the policy, the path bounds — is unchanged.
        return LocalTransport()

    raise ConfigError(
        f"unknown transport {name!r}. Known transports: "
        f"{', '.join(KNOWN_TRANSPORTS)}. A site declares this as "
        f"local_mode.transport in its site.conf."
    )
