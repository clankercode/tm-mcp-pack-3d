"""Task 9 live conformance through tools/call.py (skipped without a game; see conftest.py)."""
import copy
import time

import pytest

# The brief's canonical example (docs/brief/README.md), verbatim apart from the scene name.
CANONICAL = {
    "scene": "shortcut",
    "layer": "overlay",
    "objects": [
        {"id": "zone", "kind": "box", "min": [480, 9, 520], "max": [544, 25, 584], "color": "info"},
        {"id": "route", "kind": "path", "points": [[400, 10, 500], [470, 12, 540], [520, 18, 560], [600, 10, 620]],
         "smooth": "catmull", "stroke": {"style": "screen", "widthPx": 5}, "endCap": "arrow"},
        {"id": "ball", "kind": "sphere", "radiusM": 0.8, "follow": {"path": "route", "durationSec": 4, "loop": "loop"}},
        {"id": "note", "kind": "callout", "anchor": {"object": "ball"}, "text": "Shortcut: 1.2 s faster",
         "target": {"screen": [0.72, 0.18]}},
    ],
}


def test_status_reports_renderer_and_capture_note(bridge):
    status = bridge.ok("Draw3D.Status")
    renderer = status["renderer"]
    assert renderer["mode"] in ("vector", "native")
    if renderer["mode"] == "native":
        assert "reason" not in renderer
    else:
        reason = renderer["reason"]
        assert reason in ("binding", "dll_missing", "abi_mismatch", "disabled_by_setting", "signature_mode", "device_lost") \
            or reason.split(":")[0] in ("unsupported_build", "bind_failed", "bad_format", "gate_failed"), reason
    assert status["build"]["exe"]
    assert status["capture"]["nativeScreenshot"] is False
    assert status["capture"]["recommended"] == "window grab"
    for key in ("build", "native", "images", "camera", "mapEpoch", "scenes", "warnings"):
        assert key in status, key
    rebind = bridge.ok("Draw3D.Status", {"rebind": True})
    assert rebind["renderer"]["request"]["kind"] == "rebind"
    assert rebind["renderer"]["request"]["state"] in ("queued", "running", "done", "failed")


def test_canonical_example_creates(bridge, scene_name):
    request = copy.deepcopy(CANONICAL)
    request["scene"] = scene_name
    result = bridge.call("Draw3D.CreateScene", request)
    assert result["success"] is True, result
    assert result["output"]["revision"] == 1
    assert result["output"]["objectCount"] == 4
    assert result["output"]["render"]["mode"] in ("vector", "native")


# Namespace isolation between MCP and a consumer plugin: tests/live/test_parity.py test_owner_is_the_consumer
# and test_g4_two_consumers_same_name_stay_separate (Task 13 fixture).


@pytest.mark.parametrize("distance", [10, 60, 1000])
@pytest.mark.parametrize("name", ["tour", "region", "route", "callout"])
def test_demo_each_name(bridge, run_token, name, distance):
    scene = f"{run_token}-demo-{name}-{distance}"
    try:
        out = bridge.ok("Draw3D.Demo", {"name": name, "distanceM": distance, "scene": scene, "layer": "overlay"})
        assert out["scene"] == scene
        assert out["scale"] > 0
        assert out["input"]["scene"] == scene
        if distance == 10:
            assert not [w for w in out["warnings"] if "clamped" in w], out["warnings"]
        for obj in out["input"]["objects"]:
            if obj["kind"] == "callout":
                assert obj["maxDistanceM"] == max(800, 3 * distance)
        listed = bridge.ok("Draw3D.ListScenes")
        assert scene in [s["scene"] for s in listed["scenes"]]
    finally:
        bridge.call("Draw3D.CloseScene", {"scene": scene})


def test_closescene_missing_is_ok(bridge, run_token):
    out = bridge.ok("Draw3D.CloseScene", {"scene": f"{run_token}-never-created"})
    assert out["closed"] == []
    assert "no_such_scene" in out["warnings"]


def test_inspect_suggested_view_feeds_lookat(bridge, scene_name):
    # Needs a camera to drive (Visual.LookAt): the map editor, an editor test run, or a race — not the Menu.
    mode = bridge.ok("GetMode", {}).get("mode", "")
    if mode == "Menu":
        bridge.ok("EditNewMap", {"vista": "stadium155-day"})
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline and not bridge.ok("GetReadiness", {"want": "editor"}).get("ready"):
            time.sleep(1)
    request = copy.deepcopy(CANONICAL)
    request["scene"] = scene_name
    bridge.ok("Draw3D.CreateScene", request)
    inspect = bridge.ok("Draw3D.Inspect", {"scene": scene_name})
    view = inspect["suggestedView"]
    assert view is not None, inspect
    assert set(view) == {"target", "targetDistance"}
    assert set(view["target"]) == {"x", "y", "z"}
    assert inspect["occlusion"] == "unknown"
    looked = bridge.call("Visual.LookAt", view)
    assert looked["success"] is True, looked
    bridge.call("Visual.RestoreCameraState", {"slot": "auto"})
