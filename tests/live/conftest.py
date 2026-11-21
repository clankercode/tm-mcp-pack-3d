"""Live fixtures: every test here talks to a running game through tm-control-mcp's tools/call.py.

The bridge port is TM_MCP_PORT (default 30500, the leased test instance). Before anything else, one
GetReadiness probe with a 5 s timeout decides whether the game is there; if not, every live test is skipped,
so `pytest tests/live -q` is safe to run with no game.
"""
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys

import pytest

ROOT = Path(__file__).resolve().parents[2]


def _my_plugins():
    """tm-control-mcp sits beside the MAIN checkout; a worktree's parent is .claude/worktrees/, so
    resolve the main checkout through git before falling back to ROOT.parent."""
    candidates = [ROOT.parent]
    try:
        git = subprocess.run(
            ["git", "-C", str(ROOT), "rev-parse", "--path-format=absolute", "--git-common-dir"],
            capture_output=True, text=True, check=True).stdout.strip()
        candidates.insert(0, Path(git).resolve().parent.parent)
    except (subprocess.CalledProcessError, OSError):
        pass
    for base in candidates:
        if (base / "tm-control-mcp" / "tools" / "call.py").is_file():
            return base
    return ROOT.parent


MY_PLUGINS = _my_plugins()
CALL_PY = MY_PLUGINS / "tm-control-mcp" / "tools" / "call.py"
ADAPTER = MY_PLUGINS / "tm-control-mcp" / "mcp-cli" / "target" / "debug" / "tm-control-mcp"
HOST = "127.0.0.1"
PROBE_TIMEOUT_S = 5.0
MAX_CLI_INPUT = 100_000  # bytes of JSON sent as one call.py argument; larger inputs use the socket directly


def bridge_port():
    """The bridge port from TM_MCP_PORT. There is no default: an unset port skips the live tests (fail closed),
    so a plain `pytest` never reaches whichever game happens to listen on a well-known port."""
    raw = os.environ.get("TM_MCP_PORT", "").strip()
    if not raw:
        return None
    port = int(raw)
    if not 1 <= port <= 65535:
        raise ValueError("TM_MCP_PORT must be between 1 and 65535")
    return port


class Bridge:
    """Calls tools through call.py over the bridge socket. Returns the parsed response."""

    def __init__(self, port):
        self.port = port

    def raw(self, tool, payload, timeout=10.0):
        text = json.dumps(payload, separators=(",", ":"))
        if len(text) > MAX_CLI_INPUT:
            return self.socket(tool, payload, timeout)
        proc = subprocess.run(
            [sys.executable, "-B", str(CALL_PY), tool, text,
             "--host", HOST, "--port", str(self.port), "--timeout", str(timeout), "--skip-process-check"],
            capture_output=True, text=True, timeout=timeout + 30)
        try:
            return json.loads(proc.stdout)
        except json.JSONDecodeError as exc:
            raise AssertionError(f"call.py {tool}: unparseable output {proc.stdout[:400]!r} stderr {proc.stderr[:400]!r}") from exc

    def socket(self, tool, payload, timeout):
        """The same request call.py sends ({route: call, tool, input} plus a newline), for inputs too large
        for one command-line argument (Linux caps one argument at 128 KiB)."""
        request = (json.dumps({"route": "call", "tool": tool, "input": payload}, separators=(",", ":")) + "\n").encode()
        with socket.create_connection((HOST, self.port), timeout=timeout) as sock:
            sock.settimeout(timeout)
            sock.sendall(request)
            sock.shutdown(socket.SHUT_WR)
            chunks = []
            while True:
                chunk = sock.recv(65536)
                if not chunk:
                    break
                chunks.append(chunk)
                if b"\n" in chunk:
                    break
        return json.loads(b"".join(chunks).decode().strip())

    def call(self, tool, payload=None, timeout=10.0):
        """The tool's result object ({success, output} or the pack's error shape)."""
        response = self.raw(tool, payload or {}, timeout)
        assert response.get("ok") is True, f"{tool}: transport failure {response}"
        return response["data"]["result"]

    def ok(self, tool, payload=None, timeout=10.0):
        result = self.call(tool, payload, timeout)
        assert result.get("success") is True, f"{tool} {payload}: {result}"
        return result["output"]


def probe(port):
    """One GetReadiness call with a 5 s timeout. True when the bridge answered."""
    if not CALL_PY.is_file():
        return False, f"missing {CALL_PY}"
    try:
        proc = subprocess.run(
            [sys.executable, "-B", str(CALL_PY), "GetReadiness", "{}", "--host", HOST, "--port", str(port),
             "--timeout", str(PROBE_TIMEOUT_S), "--skip-process-check"],
            capture_output=True, text=True, timeout=PROBE_TIMEOUT_S + 10)
        response = json.loads(proc.stdout)
    except (subprocess.TimeoutExpired, json.JSONDecodeError, OSError) as exc:
        return False, f"GetReadiness probe failed: {exc}"
    if response.get("ok") is not True:
        return False, f"GetReadiness on {HOST}:{port}: {response.get('error', response)}"
    return True, ""


@pytest.fixture(scope="session")
def bridge():
    port = bridge_port()
    if port is None:
        pytest.skip("game not available (TM_MCP_PORT not set; live tests need an explicit lease port)")
    if not os.environ.get("OPENPLANET_DIR", "").strip():
        pytest.skip("game not available (OPENPLANET_DIR not set; live tests stage fixtures into the lease prefix)")
    alive, why = probe(port)
    if not alive:
        pytest.skip(f"game not available ({why})")
    b = Bridge(port)
    status = b.call("Draw3D.Status")
    if status.get("success") is not True:
        pytest.skip(f"Draw3D pack not loaded on port {port}: {status}")
    return b


@pytest.fixture(scope="session")
def run_token():
    """A per-run prefix for scene names, so tests never touch real scenes."""
    return "t9-" + secrets.token_hex(3)


@pytest.fixture
def scene_name(request, run_token, bridge):
    """A fresh scene name for one test, closed afterwards."""
    name = f"{run_token}-{request.node.name}"[:48].replace("[", "-").replace("]", "").replace("_", "-")
    yield name
    bridge.call("Draw3D.CloseScene", {"scene": name})


def adapter_available():
    return ADAPTER.is_file() and os.access(ADAPTER, os.X_OK)
