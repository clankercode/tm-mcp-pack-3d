"""Task 13: export parity and G4 owner checks (spec 06 § Parity requirement, spec 04 § Scenes).

For every case in tests/parity/*.json, `Draw3D::X(I)` from the consumer fixture and MCP `Draw3D.X(I)`, each from
an equivalent starting state in its own namespace, return the same JSON apart from `owner` and the volatile
fields below. Skipped without a game (conftest.py). Needs a DEV build of the pack (G4 has not passed, so a
release build returns owner_unavailable for plugin scene operations; that is checked separately).
"""
import copy
import json
from pathlib import Path
import time

import pytest

from fixture import export, load, unload

ROOT = Path(__file__).resolve().parents[2]
CASES = sorted((ROOT / "tests" / "parity").glob("[0-9][0-9]-*.json"))
# Fields that differ by design (owner) or with time and the camera between the two calls.
VOLATILE = {"owner", "frame", "ttlRemainingSec", "timeSec", "distanceM", "screen", "queuedAtMs", "finishedAtMs",
            "expired", "createdSeq", "camera",  # camera: Inspect's live view, which can move between the calls
            "render"}  # render: {mode, reason} follows the renderer, which can finish binding between the two calls
# Inspect fields of objects whose position animates (follow/pulse/reveal) move between the two calls.
ANIMATED_INSPECT = {"pixelSize", "screenBox", "screen", "state"}
# Status-only keys: process-wide state (per-owner scene counts, stats) that moves between the two calls.
STATUS_VOLATILE = {"native", "images", "mapEpoch", "scenes", "warnings", "pack", "frame"}


def scrub(value, scene=None, drop=frozenset(VOLATILE)):
    if isinstance(value, dict):
        return {k: scrub(v, scene, drop) for k, v in value.items() if k not in drop}
    if isinstance(value, list):
        return [scrub(v, scene, drop) for v in value]
    if isinstance(value, str) and scene:
        return value.replace(scene, "{scene}")
    return value


def animated_ids(case):
    ids = set()
    for setup in case.get("setup", []):
        for o in setup.get("objects", []):
            if any(k in o for k in ("follow", "pulse", "reveal")):
                ids.add(o["id"])
    return ids


def scrub_animated(result, case):
    """Inspect: drop the screen-space fields of objects that move with scene time (the two calls are frames apart)."""
    ids = animated_ids(case)
    out = result.get("output") if isinstance(result, dict) else None
    if not ids or not isinstance(out, dict) or not isinstance(out.get("objects"), list):
        return result
    result = copy.deepcopy(result)
    for o in result["output"]["objects"]:
        if o.get("id") in ids:
            for k in ANIMATED_INSPECT:
                o.pop(k, None)
    for k in ("center", "suggestedView"):  # framing depends on the animated objects' current positions
        result["output"].pop(k, None)
    return result


def fill(value, scene):
    return json.loads(json.dumps(value).replace("{scene}", scene))


def only_scene(result, scene):
    """ListScenes lists a whole namespace; keep this case's scene."""
    if result.get("success") and isinstance(result.get("output", {}).get("scenes"), list):
        result = copy.deepcopy(result)
        result["output"]["scenes"] = [s for s in result["output"]["scenes"] if s.get("scene") == scene]
    return result


@pytest.fixture(scope="module")
def consumer(bridge):
    pack = load(bridge, "draw3d-consumer")
    versions = bridge.ok(f"{pack}.Versions")
    assert versions["api"] == 2 and versions["schema"] == 2, versions  # ABI 1.1 (R77 world layer)
    yield pack
    unload(bridge, "draw3d-consumer")


def test_corpus_size():
    assert len(CASES) >= 40, len(CASES)


@pytest.mark.parametrize("path", CASES, ids=[p.stem for p in CASES])
def test_export_matches_mcp(bridge, consumer, run_token, path):
    case = json.loads(path.read_text())
    scene = f"{run_token}-p{path.stem[:2]}"
    tool, payload = case["tool"], fill(case["input"], scene)
    results = []
    for side in ("mcp", "export"):
        call = (lambda t, i: bridge.call(f"Draw3D.{t}", i)) if side == "mcp" else (lambda t, i: export(bridge, consumer, t, i))
        call("CloseScene", {"scene": scene})
        for setup in case.get("setup", []):
            r = call("CreateScene", fill(setup, scene))
            assert r.get("success") is True, f"{side} setup: {r}"
        results.append(only_scene(call(tool, payload), scene))
        call("CloseScene", {"scene": scene})
    drop = VOLATILE | STATUS_VOLATILE if tool == "Status" else VOLATILE
    if tool == "Inspect":
        results = [scrub_animated(r, case) for r in results]
    mcp, exp = (scrub(r, scene, drop) for r in results)
    if tool == "ListScenes":
        # Each side lists exactly this case's scene (from its setup), in its own namespace.
        for side, r in (("mcp", mcp), ("export", exp)):
            assert r.get("success") is True, f"{side}: {r}"
            assert [e["scene"] for e in r["output"]["scenes"]] == ["{scene}"], f"{side}: {r}"
    if tool == "Status":
        assert mcp["output"].keys() == exp["output"].keys()
        assert mcp["output"]["renderer"]["mode"] == exp["output"]["renderer"]["mode"]
        return
    assert mcp == exp, f"{path.name}\nMCP:    {json.dumps(mcp)}\nexport: {json.dumps(exp)}"


def test_owner_is_the_consumer(bridge, consumer, run_token):
    scene = f"{run_token}-own"
    out, executing = export(bridge, consumer, "CreateScene", {"scene": scene, "objects": [], "scope": "session", "ttlSec": 60, "layer": "overlay"},
                            with_executing=True)
    # R66: the fixture's worker runs in its own context. If this is tm-control-mcp, own-context attribution is
    # unimplementable and the owner design escalates (option B).
    assert executing == "draw3d-consumer", f"worker executing plugin is {executing!r} (R66 escalation)"
    assert out["success"] is True, out
    got = export(bridge, consumer, "GetScene", {"scene": scene})
    assert got["output"]["owner"] == "plugin:draw3d-consumer", got
    # The same name is a different scene for MCP.
    assert bridge.call("Draw3D.GetScene", {"scene": scene})["code"] == "no_such_scene"
    export(bridge, consumer, "CloseScene", {"scene": scene})


def test_g4_two_consumers_same_name_stay_separate(bridge, consumer, run_token):
    other = load(bridge, "draw3d-consumer-b")
    scene = f"{run_token}-g4"
    try:
        a = export(bridge, consumer, "CreateScene", {"scene": scene, "objects": [{"id": "a", "kind": "sphere", "center": [0, 0, 0]}], "scope": "session", "ttlSec": 60, "layer": "overlay"})
        b = export(bridge, other, "CreateScene", {"scene": scene, "objects": [{"id": "b", "kind": "ring", "center": [0, 0, 0]}], "scope": "session", "ttlSec": 60, "layer": "overlay"})
        assert a["success"] and b["success"], (a, b)
        ga = export(bridge, consumer, "GetScene", {"scene": scene})["output"]
        gb = export(bridge, other, "GetScene", {"scene": scene})["output"]
        assert [o["id"] for o in ga["objects"]] == ["a"] and ga["owner"] == "plugin:draw3d-consumer"
        assert [o["id"] for o in gb["objects"]] == ["b"] and gb["owner"] == "plugin:draw3d-consumer-b"
        # Typed exports attribute the same way as Call.
        typed = export(bridge, other, "GetScene", {"scene": scene}, typed=True)
        assert typed["output"]["owner"] == "plugin:draw3d-consumer-b"
        # A consumer unload removes only its scenes, within 1 s.
        unload(bridge, "draw3d-consumer-b")
        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline:
            counts = bridge.ok("Draw3D.Status")["scenes"]
            if "plugin:draw3d-consumer-b" not in counts:
                break
            time.sleep(0.1)
        gone_after = time.monotonic() - (deadline - 3.0)
        assert "plugin:draw3d-consumer-b" not in bridge.ok("Draw3D.Status")["scenes"]
        assert gone_after <= 1.5, f"took {gone_after:.2f} s (the 1 s check plus call latency)"
        assert export(bridge, consumer, "GetScene", {"scene": scene})["success"] is True
    finally:
        export(bridge, consumer, "CloseScene", {"scene": scene})
        unload(bridge, "draw3d-consumer-b")


def test_builders_produce_valid_objects(bridge, consumer, run_token):
    built = bridge.ok(f"{consumer}.Build")
    assert built["V3"] == [1, 2.5, -3]
    assert built["OkTrue"] is True and built["OkFalse"] is False and built["CodeOk"] == "" and built["CodeErr"] == "no_such_scene"
    assert built["OpPatch"] == {"op": "patch", "id": "s", "set": {"color": "focus"}}
    scene = f"{run_token}-build"
    objs = [built[k] for k in ("BoxMinMax", "BoxCenter", "PathPoints", "Tube", "SphereAt", "SphereFollow", "RingAt", "CalloutAt", "CalloutOn")]
    try:
        r = export(bridge, consumer, "CreateScene", {"scene": scene, "objects": objs, "scope": "session", "ttlSec": 60, "layer": "overlay"})
        assert r["success"] is True, r
        assert r["output"]["objectCount"] == len(objs)
        # Removing s leaves CalloutOn dangling, so the whole transaction is rejected and nothing changes.
        r = export(bridge, consumer, "ApplyScene", {"scene": scene, "ops": [built["OpPatch"], built["OpRemove"]]})
        assert r["success"] is False, r
        assert export(bridge, consumer, "GetScene", {"scene": scene})["output"]["revision"] == 1
    finally:
        export(bridge, consumer, "CloseScene", {"scene": scene})


def test_demo_has_no_export(bridge, consumer):
    r = export(bridge, consumer, "Demo", {"name": "tour"})
    assert r["success"] is False and r["code"] == "bad_request", r
