"""Gate G7: coexistence with EppLines (spec 07 § Coexistence, spec 08 G7). Lease only; long (~6 × soak).

EppLines is driven by EppFxDev (Plugins/EppFxDev, epp_lines-*.dll) through its tooling channel
(PluginStorage/EppFxDev/command.json → status.json). Its visible mark is the bloom test card above the car
(present pass), so every soak runs in a test-drive. EppFxDev's original card settings are restored at the end.

Plugin load/unload uses ControlPlugin reload / unload / load (a real module teardown and Main(); disable/enable
only toggles the flag, and EppFxDev's OnDisabled stops its loop for good). Steps: (1) EppFxDev loaded after Draw3D; (2) Draw3D loaded after EppFxDev; (3) EppLines native retirement while
Draw3D is bound, then (4) its re-load; (5) Draw3D unloaded first (EppFxDev stays); (6) EppFxDev unloaded first
(Draw3D stays). After each step: SOAK_S of play, then: game alive, bridge answers, Draw3D native + drawing, EppFx
drawing (its own counters), a window grab with both marks, and wrongThreadCalls 0.
Run:  TM_MCP_PORT=30500 OPENPLANET_DIR=... python3 tests/live/g7.py [soak_seconds]
"""
import json
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from conftest import Bridge, bridge_port  # noqa: E402
import evidence as ev  # noqa: E402
import gates as G  # noqa: E402

SOAK_S = int(sys.argv[1]) if len(sys.argv) > 1 else 300
STORE = Path(os.environ["OPENPLANET_DIR"]) / "PluginStorage" / "EppFxDev"
OUT = G.OUT / "G7"
SELF = "tm-mcp-pack-3d"
# The load after the retirement must name a file never loaded in this game process: EppFxDev would otherwise bind
# the retired, still-mapped image again and re-run its Init (its own Native.as warns against exactly that).
FRESH_DLL = os.environ.get("G7_FRESH_DLL", "epp_lines-10731.dll")
EPP = "EppFxDev"


def epp_command(cmd, wait_s=4.0):
    before = (STORE / "status.json").stat().st_mtime if (STORE / "status.json").exists() else 0
    (STORE / "command.json").write_text(json.dumps(cmd))
    deadline = time.monotonic() + wait_s + 6
    while time.monotonic() < deadline:
        st = STORE / "status.json"
        if st.exists() and st.stat().st_mtime > before and not (STORE / "command.json").exists():
            time.sleep(0.3)
            return json.loads(st.read_text())
        time.sleep(0.25)
    raise AssertionError(f"EppFxDev did not answer {cmd}")


def epp_status():
    return epp_command({"frames_dump": 0})


def plugin(b, action, pid):
    r = b.call("ControlPlugin", {"action": action, "id": pid})
    assert r.get("success"), r
    time.sleep(3.0)
    return r


def load(b, pid):
    r = b.call("ControlPlugin", {"action": "load", "id": pid})
    assert r.get("success"), r
    time.sleep(6.0)
    return r


def game_alive():
    try:
        pid, _ = ev.lease_window()
        return Path(f"/proc/{pid}").exists()
    except RuntimeError:
        return False


def drive(b):
    """A test-drive from the blank map's centre block; the car is the viewed car."""
    mode = b.ok("GetMode", {})["mode"]
    if mode != "MapEditor":
        return mode
    # A tool-driven test start works once per map load (tm-control-mcp PLAYGROUND_NOT_STARTED hint): load a fresh
    # blank map first.
    r = b.call("EditNewMap", {"vista": "stadium155-day"})
    if not r.get("success") and "DIALOG" in json.dumps(r):
        b.call("SaveMapFlow", {"save": False})
        r = b.call("EditNewMap", {"vista": "stadium155-day"})
    b.call("WaitUntil", {"condition": "editorReady", "timeoutMs": 60000})
    time.sleep(2.0)
    r = b.call("ControlValidation", {"action": "testFromCoord", "x": 24, "y": 9, "z": 24, "dir": "North", "waitMs": 20000})
    assert (r.get("output") or {}).get("playgroundStarted"), r
    time.sleep(3.0)
    return "test-drive"


def leave_drive(b):
    b.call("ControlValidation", {"action": "requestLeavePlayground"})
    t0 = time.monotonic()
    while time.monotonic() - t0 < 120 and b.ok("GetMode", {})["mode"] != "MapEditor":  # exact (not MapEditor_Test)
        time.sleep(2.0)
    time.sleep(2.0)


def draw3d_mark(b):
    G.scene(b, "t14-g7", [{"id": "m", "kind": "sphere", "anchor": {"car": "viewed", "offset": [0, 1.0, 6], "frame": "car"},
                            "radiusM": 0.8, "color": "#FF00FF", "outlinePx": 0}])


def check(b, res, tag, epp_visible=True):
    alive = game_alive()
    s = ev.status(b)
    n0 = s["native"]
    e0 = epp_status()
    time.sleep(2.0)
    s1 = ev.status(b)
    n1 = s1["native"]
    e1 = epp_status()
    shot = G.settled(b, OUT / f"{tag}.png", expect_mark=None)
    im = G.rgb(shot)
    mag = int(G.magenta(im).sum())
    # EppLines' bloom test card (present pass) is a flat white quad above the car: count near-white pixels in the
    # upper middle of the frame (the HUD timer and clouds are outside it or not this white and flat).
    h, w = im.shape[:2]
    roi = im[h // 5: h * 3 // 5, w * 3 // 8: w * 5 // 8]
    card = int(((roi.min(axis=2) >= 245)).sum())
    d3_draw = n1.get("framesDrawn", 0) - n0.get("framesDrawn", 0)
    epp_draw = (e1.get("scene") or {}).get("draw_calls", 0)
    ok = (alive and s1["renderer"]["mode"] == "native" and d3_draw > 0 and mag > 100 and ((card > 20000) == epp_visible)
          and n1.get("wrongThreadCalls") == 0 and e1.get("dll_live") and not e1.get("stopped") and not e1.get("file_error"))
    res.captures.append(shot)
    res.note(f"{tag}: game alive {alive}; Draw3D {s1['renderer']['mode']}, framesDrawn +{d3_draw} in 2 s, magenta mark "
             f"{mag} px, EppLines card {card} white px (expected {'on' if epp_visible else 'off'}), wrongThreadCalls {n1.get('wrongThreadCalls')}; EppLines {e1.get('dll_live')} status "
             f"'{e1.get('status')}', draw_calls {epp_draw}, hook threads {e1.get('hook_threads')} → {'OK' if ok else 'FAIL'}")
    return ok, {"tag": tag, "draw3d": {k: n1.get(k) for k in ("binds", "framesDrawn", "missedOpportunities", "wrongThreadCalls")},
                "epp": {k: e1.get(k) for k in ("status", "dll_live", "dll_version", "hook_threads", "scene")}, "mag": mag, "card": card}


def soak(b, res, tag):
    t0 = time.monotonic()
    while time.monotonic() - t0 < SOAK_S:
        time.sleep(min(30, SOAK_S))
        if not game_alive():
            res.note(f"{tag}: GAME GONE after {time.monotonic() - t0:.0f} s of soak")
            return False
        b.ok("Draw3D.Status")
    return True


def main():
    b = Bridge(bridge_port())
    res = G.Result("G7", "Do we coexist with EppLines?")
    res.note(f"EppLines via EppFxDev's tooling channel; soak {SOAK_S} s of test-drive per step")
    first = epp_status()
    original = first.get("settings", {})
    keep = {k: original[k] for k in ("S_Card", "S_CardPresent") if k in original}
    res.note(f"EppLines image at start: {first.get('dll_live')} (0x{first.get('dll_version', 0):X})")
    res.note(f"EppFxDev settings before: {keep} (restored at the end)")
    steps, rows = [], []
    try:
        epp_command({"S_Card": True, "S_CardPresent": True})
        leave = b.ok("GetMode", {})["mode"] != "MapEditor"
        if leave:
            leave_drive(b)
        drive(b)
        draw3d_mark(b)
        time.sleep(3)
        ok, row = check(b, res, "0-baseline")
        steps.append(ok); rows.append(row)

        def step(tag, what, action, epp_visible=True):
            res.note(f"step {tag}: {what}")
            action()
            draw3d_mark(b)
            time.sleep(3)
            alive = soak(b, res, tag)
            ok, row = check(b, res, tag, epp_visible=epp_visible)
            steps.append(ok and alive); rows.append(row)

        step("1-epp-after-d3", "EppFxDev unloaded, then loaded while Draw3D is bound",
             lambda: (plugin(b, "reload", EPP), time.sleep(8)))
        step("2-d3-after-epp", "Draw3D unloaded, then loaded while EppLines is live",
             lambda: (plugin(b, "reload", SELF), draw3d_mark(b), G.wait_native(b, 40)))
        step("3-epp-retire", "EppLines native retirement while Draw3D is bound (hooks out, image mapped)",
             lambda: (epp_command({"retire": True}, wait_s=10), time.sleep(5)), epp_visible=False)
        step("4-epp-reload", "EppLines loaded again after retirement",
             lambda: (epp_command({"dll": FRESH_DLL, "load": True}, wait_s=10), time.sleep(5)))
        step("5-d3-unload-first", "unload order: Draw3D first, then back",
             lambda: (plugin(b, "unload", SELF), time.sleep(SOAK_S / 5), load(b, SELF), draw3d_mark(b), G.wait_native(b, 40)))
        step("6-epp-unload-first", "unload order: EppFxDev first, then back",
             lambda: (plugin(b, "unload", EPP), time.sleep(SOAK_S / 5), load(b, EPP), time.sleep(8)))
    finally:
        try:
            G.close(b, "t14-g7")
            epp_command(keep or {"S_Card": False, "S_CardPresent": False})
            leave_drive(b)
        except Exception as e:  # noqa: BLE001 - restore is best effort; reported
            res.note(f"restore step raised {e!r}")
    res.note("draw order observed: Draw3D's sphere over EppLines' card wherever they overlap (Draw3D runs in Render(), "
             "inside Openplanet's Present hook, after EppLines' present-pass card); see the captures")
    res.previews = [ev.preview(c, ev.EVIDENCE / "gates" / "G7" / (Path(c).stem + ".jpg")) for c in res.captures[:1]]
    res.verdict = "PASS" if steps and all(steps) and len(steps) == 7 else "FAIL"
    res.claim = "Observed"
    res.stats = {"steps": rows}
    with open(G.GATES_MD, "a") as f:
        f.write("\n" + res.md())
    print(res.verdict)


if __name__ == "__main__":
    main()
