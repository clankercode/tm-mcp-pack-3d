"""G8 solo row alone: the world layer in solo play (Race) on an Openplanet School mode map.

Run on a lease only:
  TM_MCP_PORT=<port> OPENPLANET_DIR=<lease OpenplanetNext> DRAW3D_SOLO_SCHOOL_MAP=School/School_<uid>.Map.Gbx \
  DRAW3D_SOLO_SCHOOL_UID=<uid> python3 tests/live/g8_solo.py

The uid is the one GetSchoolModeMaps returned. The map is refused unless its file name passes
gates.solo_map_allowed, and the run aborts (back to the menu, no scene drawn) unless the live map uid
after PlayMap equals DRAW3D_SOLO_SCHOOL_UID. Never an official campaign/Training/TOTD map or a copy.
Writes docs/evidence/g8-solo/ (JPEG previews, per-capture records, result.json); raw PNGs under raw/.
"""
import json
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gates  # noqa: E402
import evidence as ev  # noqa: E402
from conftest import Bridge, bridge_port  # noqa: E402

SCHOOL_UID = os.environ.get("DRAW3D_SOLO_SCHOOL_UID", "")
OUT = ev.EVIDENCE / "g8-solo"
RAW = ev.RAW / "g8-solo"
SCENE = "g8-solo"


def sphere(offset, radius):
    # frame "car": offset is (left, up, forward). The default world frame put [0,1,6] 6 m along world +z,
    # which is off to the side on School #01 (car faces -x) - Inspect said "offscreen", 0 px drawn.
    return {"id": "m", "kind": "sphere", "color": "#FF00FF",
            "anchor": {"car": "viewed", "offset": offset, "frame": "car"}, "radiusM": radius, "outlinePx": 0}


def magenta_px(png):
    im = gates.rgb(png)
    return int(((im[..., 0] > 180) & (im[..., 2] > 180) & (im[..., 1] < 90)).sum())


def to_menu(b):
    r = b.call("BackToMainMenu", {})
    if not r.get("success") and "DIALOG" in json.dumps(r):
        b.call("SaveMapFlow", {"save": False})
        b.call("BackToMainMenu", {})
    t0 = time.monotonic()
    while time.monotonic() - t0 < 60 and b.ok("GetMode", {}).get("mode", "") != "Menu":
        time.sleep(2.0)


def set_cam(b, mode):
    """Switch the Race camera (dropped while the overlay is up, so hide it first); readback, not success."""
    b.call("ControlOverlay", {"action": "hide", "settleFrames": 4})
    r = b.call("ControlPlayCamera", {"action": "set_mode", "mode": mode, "settleFrames": 10})
    time.sleep(1.0)
    got = (b.call("ControlPlayCamera", {"action": "get"}).get("output") or {})
    print(f"[solo] camera -> {mode}: switched {(r.get('output') or {}).get('switched')}, now "
          f"{got.get('cameraType') or got.get('type')} ({(got.get('activeControl') or {}).get('class')})")
    return {"switched": (r.get("output") or {}).get("switched"), "type": got.get("cameraType") or got.get("type"),
            "class": (got.get("activeControl") or {}).get("class")}


def shot(b, tag, objects, rows, settle=3.0):
    gates.world_scene(b, SCENE, objects)
    time.sleep(settle)
    lw, n, _ = gates.world_status(b)
    png = ev.capture(b, RAW / f"{tag}.png", hide_overlay=True)[0]
    ev.preview(png, OUT / f"{tag}.jpg", width=1920)
    rec = png.with_suffix(".json")
    if rec.exists():
        (OUT / f"{tag}.capture.json").write_text(rec.read_text())
    depth = lw.get("depth") or {}
    insp = b.call("Draw3D.Inspect", {"scene": SCENE}).get("output") or {}
    state = [o.get("state") for o in insp.get("objects", [])]
    row = {"inspect": state, "occlusion": insp.get("occlusion"), "tag": tag, "objects": objects, "available": lw.get("available"), "reason": lw.get("reason"),
           "sceneDepthState": n.get("sceneDepthState"), "depth": depth, "worldSkipped": lw.get("worldSkipped"),
           "magentaPx": magenta_px(png), "preview": str((OUT / f"{tag}.jpg").relative_to(ev.ROOT)),
           "framesDrawn": n.get("framesDrawn"), "worldRecordsDrawn": n.get("worldRecordsDrawn"),
           "ok": lw.get("available") is True and n.get("sceneDepthState") == 1 and bool(depth.get("w"))
           and magenta_px(png) >= 200}
    rows.append(row)
    print(f"[solo] {tag}: available {row['available']} (reason '{row['reason']}'), state {row['sceneDepthState']}, "
          f"depth {depth.get('w')}x{depth.get('h')} fmt {depth.get('format')}, inspect {state}, "
          f"framesDrawn {row['framesDrawn']}, magenta {row['magentaPx']} px "
          f"-> {'OK' if row['ok'] else 'FAIL'}")
    return row


def main():
    if not gates.solo_map_allowed(gates.SOLO_MAP) or not SCHOOL_UID or SCHOOL_UID not in gates.SOLO_MAP:
        raise SystemExit(f"refusing map {gates.SOLO_MAP!r} / uid {SCHOOL_UID!r}: School mode maps only")
    b = Bridge(bridge_port())
    result = {"map": {"path": gates.SOLO_MAP, "expectedUid": SCHOOL_UID}, "rows": [], "notes": []}
    b.ok("MaxFPS", {"fps": 120})
    result["maxFps"] = b.ok("MaxFPS", {})
    to_menu(b)
    pm = b.call("PlayMap", {"path": gates.SOLO_MAP, "waitMs": 30000})
    if not pm.get("success"):
        raise SystemExit(f"PlayMap failed: {pm!r}")
    mode, gm = "", {}
    t0 = time.monotonic()
    while time.monotonic() - t0 < 90:
        gm = b.ok("GetMode", {})
        mode = gm.get("mode", "")
        if mode == "Race" and gm.get("mapUid"):
            break
        time.sleep(2.0)
    result["mode"] = gm
    live_uid = gm.get("mapUid", "")
    info = b.call("GetMapInfo", {})
    result["mapInfo"] = info.get("output")
    if live_uid != SCHOOL_UID:
        to_menu(b)
        gates.ev.write_json(OUT / "result.json", {**result, "verdict": "ABORTED", "why": f"live uid {live_uid!r}"})
        raise SystemExit(f"ABORT: live map uid {live_uid!r} != School uid {SCHOOL_UID!r} (mode {mode!r}); back to menu")
    print(f"[solo] mode {mode}, selfHosted {gm.get('selfHosted')}, map '{gm.get('mapName')}' uid {live_uid} == School uid")
    try:
        # First CreateScene after a bind can report a transient out_of_band: let it settle, then replace.
        try:
            gates.world_scene(b, SCENE, [sphere([0, 1.0, 6], 0.8)])
        except AssertionError as e:
            result["notes"].append(f"first CreateScene: {e}")
        time.sleep(1.5)
        result["cameras"] = {}
        for cam in ("cam1", "cam3"):  # chase cam frames car + sphere; cam3 is the in-car view the spawn gave
            result["cameras"][cam] = set_cam(b, cam)
            shot(b, f"solo-{cam}", [sphere([0, 1.0, 6], 0.8)], result["rows"], settle=3.0)
            # Occlusion still: the sphere centred on the road surface, so the road should cut its lower half.
            shot(b, f"solo-{cam}-ground-cut", [sphere([0, 0.0, 6], 1.2)], result["rows"], settle=2.0)
        gm2 = b.ok("GetMode", {})
        result["modeAfter"] = gm2
        result["stats"] = {k: (ev.status(b).get("native") or {}).get(k) for k in (
            "framesDrawn", "drawOpportunities", "missedOpportunities", "binds", "sceneDepthState")}
    finally:
        try:
            gates.close(b, SCENE)
        except Exception:  # noqa: BLE001
            pass
    result["verdict"] = "PASS" if result["rows"] and result["rows"][0]["ok"] and \
        result["modeAfter"].get("mapUid") == SCHOOL_UID else "FAIL"
    ev.write_json(OUT / "result.json", result)
    print("[solo]", result["verdict"])


if __name__ == "__main__":
    main()
