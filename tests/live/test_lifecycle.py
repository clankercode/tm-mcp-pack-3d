"""Task 13: native lifecycle on a live game (spec 07 § Reload matrix). Skipped without a game (conftest.py).

Needs the DEV build (native is eligible only in DEV until the gates pass) on a known build profile, and a camera
(a map or the editor): binding waits for visible content and 30 stable publish ticks.
"""
import time

import pytest


SPHERE = {"id": "s", "kind": "sphere", "center": [0, 0, 0], "radiusM": 2}


def status(bridge):
    return bridge.ok("Draw3D.Status")


def wait_for(predicate, timeout_s, what):
    deadline = time.monotonic() + timeout_s
    last = None
    while time.monotonic() < deadline:
        last = predicate()
        if last:
            return last
        time.sleep(0.25)
    raise AssertionError(f"timed out waiting for {what}")


def visible_scene(bridge, scene):
    """A scene in front of the camera, so the frame has native content."""
    proj = bridge.ok("Draw3D.Status")
    if not proj["camera"]["available"]:
        pytest.skip("no camera (open a map or the editor for the native lifecycle tests)")
    r = bridge.call("Draw3D.CreateScene", {"scene": scene, "objects": [SPHERE], "scope": "session", "ttlSec": 120,
                                           "replace": True, "layer": "overlay"})
    assert r["success"] is True, r


def native_mode(bridge):
    s = status(bridge)
    if s["renderer"].get("reason", "").startswith(("unsupported_build", "gate_failed", "signature_mode", "dll_missing", "abi_mismatch")):
        pytest.skip(f"native unavailable here: {s['renderer']}")
    return s if s["renderer"]["mode"] == "native" else None


def reload_pack(bridge):
    r = bridge.raw("ControlPlugin", {"action": "reload", "id": "tm-mcp-pack-3d"}, timeout=30.0)
    assert r.get("ok") is True, r
    wait_for(lambda: bridge.raw("Draw3D.Status", {}, timeout=5.0).get("ok") is True
             and bridge.raw("Draw3D.Status", {}, timeout=5.0)["data"]["result"].get("success") is True, 30, "pack back")


def test_same_dll_reload_rebinds(bridge, run_token):
    scene = f"{run_token}-life"
    visible_scene(bridge, scene)
    before = wait_for(lambda: native_mode(bridge), 20, "native mode")
    # Status images are cached once per second: wait until the bound image is listed before counting.
    before = wait_for(lambda: (lambda s: s if s and s["images"] else None)(native_mode(bridge)), 5, "images listed")
    binds = before["native"]["binds"]
    images = len(before["images"])
    reload_pack(bridge)
    visible_scene(bridge, scene)  # scenes end with the script generation
    after = wait_for(lambda: native_mode(bridge), 20, "native mode after reload")
    # images refresh once per second: wait until the snapshot is taken after the rebind (an entry is bound).
    after = wait_for(lambda: (lambda s: s if s and any(i["state"] == "bound" for i in s["images"]) else None)(
        native_mode(bridge)), 5, "bound image listed after reload")
    assert after["native"]["binds"] == binds + 1, (binds, after["native"])
    assert len(after["images"]) == images, "the same pinned image is bound again (no new registry entry)"
    assert [i["state"] for i in after["images"]].count("bound") == 1
    bridge.call("Draw3D.CloseScene", {"scene": scene})


def test_disable_releases_binding(bridge, run_token):
    scene = f"{run_token}-dis"
    visible_scene(bridge, scene)
    wait_for(lambda: native_mode(bridge), 20, "native mode")
    r = bridge.raw("ControlPlugin", {"action": "disable", "id": "tm-mcp-pack-3d"}, timeout=30.0)
    assert r.get("ok") is True, r
    time.sleep(0.5)
    r = bridge.raw("ControlPlugin", {"action": "enable", "id": "tm-mcp-pack-3d"}, timeout=30.0)
    assert r.get("ok") is True, r
    s = wait_for(lambda: bridge.raw("Draw3D.Status", {}, timeout=5.0)["data"]["result"].get("output"), 20, "pack back")
    # OnDisabled detached synchronously: right after re-enabling, before any rebind, nothing is bound and the
    # scenes are gone. (The pixel check "no marks on the next capture" is a window grab: see docs/progress.md.)
    assert s["scenes"].get("mcp", 0) == 0 or scene not in [x["scene"] for x in bridge.ok("Draw3D.ListScenes")["scenes"]]
    assert s["renderer"]["mode"] == "vector", s["renderer"]
    assert all(i["state"] != "bound" for i in s["images"]), s["images"]


@pytest.mark.skip(reason="not tested: ControlPlugin has no kill path; unload runs OnDestroyed, so a callback-skipped "
                         "unload cannot be produced through the bridge (spec 07 reload matrix row covered by "
                         "native lifecheck releaseall_from_unbound_image_releases_bound)")
def test_callback_skipped_unload_then_vector_successor_releases():
    pass
