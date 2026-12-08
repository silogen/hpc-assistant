# Copyright Advanced Micro Devices, Inc.
#
# SPDX-License-Identifier: MIT
#
# The loopback transport is how a sandboxed agent reaches a bridge on the host. Loopback
# is shared by every process and user on the machine, so these tests are mostly about who
# does not get in.

from __future__ import annotations

import asyncio
import http.client
import json
import threading
import time

import pytest
import uvicorn

from hpc_mcp.__main__ import main
from hpc_mcp.errors import ConfigError
from hpc_mcp.loopback import (
    LOOPBACK,
    MCP_PATH,
    MICROSANDBOX_HOST,
    TOKEN_HEADER,
    TokenGate,
    bind_loopback,
    build_app,
    read_token,
    write_port_file,
)
from hpc_mcp.server import build_server

TOKEN = "t" * 43

INITIALIZE = {
    "jsonrpc": "2.0",
    "id": 1,
    "method": "initialize",
    "params": {
        "protocolVersion": "2025-06-18",
        "capabilities": {},
        "clientInfo": {"name": "test", "version": "0"},
    },
}


class RecordingApp:
    def __init__(self) -> None:
        self.scopes: list[dict] = []

    async def __call__(self, scope, receive, send) -> None:
        self.scopes.append(scope)


def call_gate(gate: TokenGate, scope: dict) -> list[dict]:
    sent: list[dict] = []

    async def receive():
        return {"type": "http.request", "body": b""}

    async def send(message):
        sent.append(message)

    asyncio.run(gate(scope, receive, send))
    return sent


def http_scope(*headers: tuple[bytes, bytes]) -> dict:
    return {"type": "http", "method": "POST", "path": MCP_PATH, "headers": list(headers)}


class TestToken:
    def test_a_generated_token_is_read_without_its_newline(self, tmp_path):
        path = tmp_path / "token"
        path.write_text(TOKEN + "\n", encoding="utf-8")
        assert read_token(path) == TOKEN

    def test_a_missing_token_file_is_refused(self, tmp_path):
        with pytest.raises(ConfigError):
            read_token(tmp_path / "absent")

    def test_a_short_token_is_refused(self, tmp_path):
        path = tmp_path / "token"
        path.write_text("hunter2", encoding="utf-8")
        with pytest.raises(ConfigError) as caught:
            read_token(path)
        assert "secrets.token_urlsafe" in str(caught.value)


TOKEN_HEADER_NAME = TOKEN_HEADER.lower().encode()


class TestGate:
    def test_a_request_without_a_token_is_refused(self):
        inner = RecordingApp()
        sent = call_gate(TokenGate(inner, TOKEN), http_scope())
        assert sent[0]["status"] == 401
        assert inner.scopes == []

    def test_a_request_with_the_wrong_token_is_refused(self):
        inner = RecordingApp()
        scope = http_scope((TOKEN_HEADER_NAME, b"x" * 43))
        sent = call_gate(TokenGate(inner, TOKEN), scope)
        assert sent[0]["status"] == 401
        assert inner.scopes == []

    def test_a_request_with_the_session_token_reaches_the_server(self):
        inner = RecordingApp()
        scope = http_scope((TOKEN_HEADER_NAME, TOKEN.encode()))
        assert call_gate(TokenGate(inner, TOKEN), scope) == []
        assert len(inner.scopes) == 1

    def test_the_token_as_a_bearer_credential_is_refused(self):
        # The AXIS proxy blocks a bearer token as a leaked credential, so a client that
        # still sends one would work outside the sandbox and fail inside it.
        inner = RecordingApp()
        scope = http_scope((b"authorization", f"Bearer {TOKEN}".encode()))
        sent = call_gate(TokenGate(inner, TOKEN), scope)
        assert sent[0]["status"] == 401
        assert TOKEN_HEADER.encode() in sent[1]["body"]
        assert inner.scopes == []

    def test_lifespan_events_pass_through(self):
        # The MCP session manager starts on lifespan startup; gating it would leave every
        # authorised request with nothing to talk to.
        inner = RecordingApp()
        call_gate(TokenGate(inner, TOKEN), {"type": "lifespan"})
        assert inner.scopes == [{"type": "lifespan"}]

    def test_other_protocols_are_dropped(self):
        inner = RecordingApp()
        call_gate(TokenGate(inner, TOKEN), {"type": "websocket", "headers": []})
        assert inner.scopes == []


class TestArguments:
    def test_http_without_a_token_file_is_refused(self, capsys):
        with pytest.raises(SystemExit) as caught:
            main(["--transport", "http"])
        assert caught.value.code == 2
        assert "--token-file" in capsys.readouterr().err

    def test_http_options_without_http_are_refused(self, tmp_path, capsys):
        with pytest.raises(SystemExit) as caught:
            main(["--token-file", str(tmp_path / "token")])
        assert caught.value.code == 2
        assert "only apply to --transport http" in capsys.readouterr().err

    def test_an_unreadable_token_fails_before_any_connection(self, tmp_path, capsys):
        code = main(["--transport", "http", "--token-file", str(tmp_path / "absent")])
        assert code == 2
        assert "token file" in capsys.readouterr().err


class TestPortFile:
    def test_the_port_is_published_whole(self, tmp_path):
        path = tmp_path / "port"
        write_port_file(path, 47123)
        assert path.read_text(encoding="utf-8") == "47123\n"
        assert list(tmp_path.iterdir()) == [path]

    def test_the_listener_is_loopback_only(self):
        sock = bind_loopback(0)
        try:
            host, port = sock.getsockname()
            assert host == "127.0.0.1"
            assert port > 0
        finally:
            sock.close()


@pytest.fixture
def served(config, transport):
    """The assembled server on an ephemeral loopback port, as the launcher runs it."""
    mcp_server, _ = build_server(config, transport=transport)
    sock = bind_loopback(0)
    port = sock.getsockname()[1]
    server = uvicorn.Server(
        uvicorn.Config(build_app(mcp_server, TOKEN), log_level="warning", lifespan="on")
    )
    thread = threading.Thread(target=server.run, kwargs={"sockets": [sock]}, daemon=True)
    thread.start()
    deadline = time.monotonic() + 10
    while not server.started:
        if time.monotonic() > deadline:
            pytest.fail("the loopback server did not start")
        time.sleep(0.02)
    yield port
    server.should_exit = True
    thread.join(timeout=10)


def post_initialize(port: int, headers: dict[str, str]) -> tuple[int, str]:
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    try:
        connection.request(
            "POST",
            MCP_PATH,
            body=json.dumps(INITIALIZE),
            headers={
                "Content-Type": "application/json",
                "Accept": "application/json, text/event-stream",
                **headers,
            },
        )
        response = connection.getresponse()
        return response.status, response.read().decode(errors="replace")
    finally:
        connection.close()


class TestServedOverLoopback:
    def test_an_unauthenticated_initialize_is_refused(self, served):
        status, _ = post_initialize(served, {})
        assert status == 401

    def test_an_authenticated_initialize_reaches_the_bridge(self, served):
        status, body = post_initialize(served, {TOKEN_HEADER: TOKEN})
        assert status == 200
        assert "hpc-mcp" in body

    def test_axis_loopback_host_header_is_accepted(self, served):
        status, body = post_initialize(
            served,
            {
                TOKEN_HEADER: TOKEN,
                "Host": f"{LOOPBACK}:{served}",
            },
        )
        assert status == 200
        assert "hpc-mcp" in body

    def test_microsandbox_host_header_is_accepted(self, served):
        # MicroSandbox guests name the WSL host loopback this way; the listener is still
        # 127.0.0.1, so only the Host header differs from Axis.
        status, body = post_initialize(
            served,
            {
                TOKEN_HEADER: TOKEN,
                "Host": f"{MICROSANDBOX_HOST}:{served}",
            },
        )
        assert status == 200
        assert "hpc-mcp" in body

    def test_microsandbox_still_requires_the_token(self, served):
        status, _ = post_initialize(
            served,
            {"Host": f"{MICROSANDBOX_HOST}:{served}"},
        )
        assert status == 401

    def test_a_foreign_host_header_is_refused_even_with_the_token(self, served):
        # What a web page reaching this port through DNS rebinding would send.
        status, _ = post_initialize(
            served,
            {TOKEN_HEADER: TOKEN, "Host": f"attacker.example:{served}"},
        )
        assert status == 421
