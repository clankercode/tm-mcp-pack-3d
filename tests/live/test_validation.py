"""The validation corpus (tests/validation/*.json) through the bridge and the real Rust MCP adapter.

Bridge path (tools/call.py): the bridge checks only top-level keys and types, so adapter cases reach the pack
only when they pass that check; every case asserts the pack's code and path, or the bridge's own
`invalid_input` for an adapter case that the bridge also rejects. Adapter path: cases with
expect.adapter = "invalid_input" are sent through `tm-control-mcp serve` over stdio and must be rejected
before the pack runs. In every case the target scene's revision is unchanged, and a request that named no
existing scene creates none (spec 05 § Published schemas). Pack errors carry the case's exact hint (spec 08 A9).
"""
import json
from pathlib import Path
import queue
import subprocess
import threading
import time

import pytest

from conftest import ADAPTER, HOST, adapter_available

CORPUS = Path(__file__).resolve().parents[1] / "validation"
CASES = sorted(CORPUS.glob("*.json"))
META = {"io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": {}}


def expand(value):
    """The corpus's compact forms: {"$repeat": [s, n]} and {"$points": n}."""
    if isinstance(value, dict):
        if set(value) == {"$repeat"}:
            text, n = value["$repeat"]
            return text * n
        if set(value) == {"$points"}:
            return [[round(i * 0.01, 2), 0, 0] for i in range(value["$points"])]
        return {k: expand(v) for k, v in value.items()}
    if isinstance(value, list):
        return [expand(v) for v in value]
    return value


def with_scene(value, scene):
    if isinstance(value, str):
        return value.replace("{scene}", scene)
    if isinstance(value, dict):
        return {k: with_scene(v, scene) for k, v in value.items()}
    if isinstance(value, list):
        return [with_scene(v, scene) for v in value]
    return value


def load(path, scene):
    return with_scene(expand(json.loads(path.read_text())), scene)


def scene_revision(bridge, scene):
    result = bridge.call("Draw3D.GetScene", {"scene": scene})
    return result["output"]["revision"] if result.get("success") else None


def fill_scenes(bridge, fill, created):
    """setupFill: create scenes from fill["input"] until this caller owns fill["count"], counting the ones
    that already exist. Names go into `created` as they are made, so the caller can close them."""
    have = len(bridge.ok("Draw3D.ListScenes")["scenes"])
    for i in range(max(0, fill["count"] - have)):
        payload = json.loads(json.dumps(fill["input"]).replace("{i}", str(i)))
        bridge.ok("Draw3D.CreateScene", payload)
        created.append(payload["scene"])
    assert len(bridge.ok("Draw3D.ListScenes")["scenes"]) == fill["count"], "setupFill did not reach its count"


@pytest.fixture
def case_scene(request, run_token, bridge):
    name = f"{run_token}-v{abs(hash(request.node.name)) % 10**8}"
    yield name
    bridge.call("Draw3D.CloseScene", {"scene": name})


@pytest.mark.parametrize("path", CASES, ids=[p.stem for p in CASES])
def test_case_bridge(bridge, case_scene, path):
    case = load(path, case_scene)
    filled = []
    try:
        for setup in case.get("setup", []):
            bridge.ok("Draw3D.CreateScene", setup)
        if "setupFill" in case:
            fill_scenes(bridge, case["setupFill"], filled)
        check_bridge_case(bridge, case_scene, path, case)
    finally:
        for name in filled:
            bridge.call("Draw3D.CloseScene", {"scene": name})


def check_bridge_case(bridge, case_scene, path, case):
    before = scene_revision(bridge, case_scene)
    response = bridge.raw("Draw3D." + case["tool"], case["input"], timeout=30)
    expect = case["expect"]
    if response.get("ok") is not True:
        # The bridge's own top-level check rejected it before the pack: only allowed for adapter cases.
        assert expect["adapter"] == "invalid_input", f"{path.stem}: bridge rejected a pack case: {response}"
    else:
        result = response["data"]["result"]
        assert result.get("success") is False, f"{path.stem}: expected {expect['pack']}, got success {result}"
        if result.get("code") == "invalid_input":
            assert expect["adapter"] == "invalid_input", f"{path.stem}: bridge invalid_input on a pack case: {result}"
        else:
            assert result.get("code") == expect["pack"]["code"], f"{path.stem}: {result}"
            assert result.get("path", "") == expect["pack"]["path"], f"{path.stem}: {result}"
            assert result.get("hint") == expect["pack"]["hint"], f"{path.stem}: hint {result.get('hint')!r}"
            assert result.get("retryable") is False
            if result["code"] == "revision_conflict":
                assert isinstance(result.get("currentRevision"), int)
    assert scene_revision(bridge, case_scene) == before, f"{path.stem}: the scene changed"


class AdapterClient:
    """`tm-control-mcp serve` over stdio, as tm-control-mcp/mcp-cli/tests/wire_smoke.py drives it."""

    def __init__(self, port):
        self.process = subprocess.Popen([str(ADAPTER), "--native-host", HOST, "--native-port", str(port)],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.messages = queue.Queue()
        self.sequence = 0
        threading.Thread(target=self._read, daemon=True).start()
        threading.Thread(target=lambda: self.process.stderr.read(), daemon=True).start()

    def _read(self):
        for line in self.process.stdout:
            try:
                self.messages.put(json.loads(line))
            except json.JSONDecodeError:
                pass

    def request(self, method, params=None, seconds=30):
        self.sequence += 1
        params = dict(params or {})
        params["_meta"] = META
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.sequence, "method": method, "params": params}) + "\n")
        self.process.stdin.flush()
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            try:
                message = self.messages.get(timeout=max(0.01, deadline - time.monotonic()))
            except queue.Empty:
                break
            if message.get("id") == self.sequence:
                return message
        raise AssertionError(f"adapter timeout on {method}")

    def close(self):
        self.process.stdin.close()
        try:
            self.process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            self.process.terminate()
            self.process.wait(timeout=3)


@pytest.fixture(scope="module")
def adapter(bridge):
    if not adapter_available():
        pytest.skip(f"no adapter binary at {ADAPTER} (cargo build in tm-control-mcp/mcp-cli)")
    client = AdapterClient(bridge.port)
    try:
        listed = client.request("tools/list")
        names = {t["name"] for t in listed["result"]["tools"]}
        if "Draw3D.CreateScene" not in names:
            pytest.skip("the adapter does not list the Draw3D tools")
        yield client
    finally:
        client.close()


ADAPTER_CASES = [p for p in CASES if json.loads(p.read_text())["expect"]["adapter"] == "invalid_input"]


@pytest.mark.parametrize("path", ADAPTER_CASES, ids=[p.stem for p in ADAPTER_CASES])
def test_case_adapter(bridge, adapter, case_scene, path):
    case = load(path, case_scene)
    for setup in case.get("setup", []):
        bridge.ok("Draw3D.CreateScene", setup)
    before = scene_revision(bridge, case_scene)
    reply = adapter.request("tools/call", {"name": "Draw3D." + case["tool"], "arguments": case["input"]})
    result = reply["result"]
    assert result.get("isError") is True, f"{path.stem}: {reply}"
    content = result["structuredContent"]
    assert content.get("code") == "invalid_input", f"{path.stem}: {content}"
    assert "path" not in content and "hint" not in content, f"{path.stem}: adapter errors carry no pack fields: {content}"
    assert scene_revision(bridge, case_scene) == before, f"{path.stem}: the scene changed"
