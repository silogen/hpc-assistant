# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# Entry point.
#
# Note that nothing here writes to stdout when serving: stdout is the MCP transport, and a
# stray print corrupts the protocol stream. Diagnostics go to stderr.

from __future__ import annotations

import argparse
import asyncio
import sys
from pathlib import Path

from .config import load_config
from .errors import HpcMcpError
from .policy import Policy
from .session import Session
from .transport import LocalTransport
from .transport.factory import build_transport


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="hpc-mcp",
        description=(
            "MCP bridge exposing HPC cluster operations as bounded tools over your own "
            "SSH connection."
        ),
    )
    parser.add_argument(
        "--config",
        type=Path,
        default=None,
        metavar="PATH",
        help=(
            "Path to .hpc-assistant.json. Defaults to the nearest one in this directory "
            "or a parent."
        ),
    )
    parser.add_argument(
        "--placement",
        choices=("remote", "local"),
        default="remote",
        help=(
            "remote: use the transport the site declares, normally SSH (the default, "
            "for an agent on your own machine). local: the agent is already on a "
            "cluster node, which overrides the site."
        ),
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help=(
            "Validate the configuration, open the connection, run the preamble, and "
            "report — then exit without serving."
        ),
    )
    parser.add_argument(
        "--transport",
        choices=("stdio", "http"),
        default="stdio",
        help=(
            "stdio: the agent starts the bridge and talks to it over a pipe (the "
            "default). http: serve on 127.0.0.1 for an agent in a sandbox that cannot "
            "reach the cluster itself; requires --token-file."
        ),
    )
    parser.add_argument(
        "--port",
        type=int,
        default=0,
        metavar="N",
        help="http only: port on 127.0.0.1. Default: any free port, see --port-file.",
    )
    parser.add_argument(
        "--port-file",
        type=Path,
        default=None,
        metavar="PATH",
        help="http only: write the port here once the bridge is ready for connections.",
    )
    parser.add_argument(
        "--token-file",
        type=Path,
        default=None,
        metavar="PATH",
        help="http only: file holding the token every request must carry in X-HPC-MCP-Token.",
    )
    return parser


def validate_transport_args(parser: argparse.ArgumentParser, args: argparse.Namespace) -> None:
    if args.transport == "http":
        if args.token_file is None:
            parser.error(
                "--transport http requires --token-file: loopback is shared by every "
                "process on this machine, so an unauthenticated endpoint is anyone's "
                "way onto the cluster."
            )
        if not 0 <= args.port <= 65535:
            parser.error(f"--port must be between 0 and 65535, got {args.port}.")
    elif args.port or args.port_file is not None or args.token_file is not None:
        parser.error("--port, --port-file and --token-file only apply to --transport http.")


async def _check(config_path: Path | None, placement: str) -> int:
    config = load_config(config_path)
    print(f"config          {config.path}")
    print(f"site            {config.site}")
    print(f"remote host     {config.remote.host}")
    print(f"project root    {config.remote.project_root}")
    print(f"account         {config.remote.account or '(unset)'}")
    print(f"file access     {config.file_access.mode}")
    print(f"audit log       {config.audit_log_path}")

    policy = Policy(config)
    local_root = config.file_access.local_root
    if policy.workspace_is_remote():
        print(
            f"workspace       WARNING: {local_root} is on "
            f"{policy.mounts.describe(local_root)}, not local disk. Searching it costs "
            f"the cluster the same as searching remotely."
        )
    else:
        print(f"workspace       {local_root} (local disk)")

    # --placement local overrides the site: the caller has asserted the agent is
    # already on a cluster node, which no config file can know. Otherwise the site
    # decides, via transport.
    transport = (
        LocalTransport()
        if placement == "local"
        else build_transport(config.transport, host=config.remote.host)
    )
    session = Session(config, policy, transport)
    try:
        outcome = await session.execute(
            ["hostname"], tool="check", include_preamble=False
        )
        if not outcome.ok:
            print(f"connection      FAILED: {outcome.stderr.strip()}", file=sys.stderr)
            return 1
        print(f"connection      ok ({outcome.stdout.strip()})")

        physical = await session.learn_root_aliases()
        if physical:
            print(f"project root    also reachable as {physical} (symlink resolved)")

        if config.preamble.is_empty():
            print("preamble        none declared")
        else:
            probe = await session.execute(
                ["true"], tool="check", include_preamble=True
            )
            if probe.ok:
                declared = ", ".join(config.preamble.modules) or (
                    f"{len(config.preamble.env)} variable(s), "
                    f"{len(config.preamble.commands)} command(s)"
                )
                print(f"preamble        ok ({declared})")
            else:
                print(
                    f"preamble        FAILED: {probe.stderr.strip()}\n"
                    f"                Everything sent to the cluster runs through the "
                    f"preamble, so fix this first.",
                    file=sys.stderr,
                )
                return 1
    finally:
        await session.close()

    print("\nReady. Point your agent's MCP configuration at `hpc-mcp`.")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        if args.check:
            return asyncio.run(_check(args.config, args.placement))

        validate_transport_args(parser, args)
        token = None
        if args.transport == "http":
            from .loopback import read_token

            # Before anything slow, so a launcher waiting on --port-file hears about a bad
            # token at once instead of after an SSH round trip.
            token = read_token(args.token_file)

        # Imported here so that --check does not pay for loading the MCP machinery.
        from .server import build_server

        config = load_config(args.config)
        # None lets build_server pick from the site; local is the caller overriding it.
        transport = LocalTransport() if args.placement == "local" else None
        server, session = build_server(config, transport=transport)

        # One round trip before serving, so the first path the cluster hands back is
        # already understood. Failure here is not fatal: an agent is often started before
        # the VPN is up, and the connection is re-established per dispatch anyway.
        try:
            asyncio.run(session.learn_root_aliases())
        except (HpcMcpError, OSError) as exc:
            print(f"hpc-mcp: could not resolve the project root yet: {exc}", file=sys.stderr)

        if token is not None:
            from .loopback import serve

            serve(server, token=token, port=args.port, port_file=args.port_file)
        else:
            server.run("stdio")
        return 0
    except HpcMcpError as exc:
        print(f"hpc-mcp: {exc}", file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
