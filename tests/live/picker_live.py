"""DEV mouse-pick marker, live: does the marker land under the cursor, on world geometry?

Run on a lease only, on an Openplanet School mode map (never a campaign/Training/TOTD map or a copy):
  TM_MCP_PORT=<port> OPENPLANET_DIR=<lease OpenplanetNext> DRAW3D_SOLO_SCHOOL_MAP=School/School_<uid>.Map.Gbx \
  DRAW3D_SOLO_SCHOOL_UID=<uid> python3 tests/live/picker_live.py [--play] [--sweep] [--trail SECONDS]

--play loads the map (uid-gated like g8_solo; aborts to the menu on mismatch). --sweep moves the X pointer over
a grid and records, per point, the picker's own pipeline numbers (Draw3D.Status picker.diag: the mouse px the
picker saw, the sample px, and where the hit reprojects) next to the pointer's window-relative position.
--trail drags the pointer along a smooth path for SECONDS (for the video). Writes docs/evidence/debug-picker/.
The pointer is driven with XSendEvent (tmc's X11Link): xdotool/XTEST motion never reaches a game on a
headless nested KWin.
"""
import argparse
import json
import math
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gates  # noqa: E402
import evidence as ev  # noqa: E402
from conftest import Bridge, bridge_port  # noqa: E402
from g8_solo import to_menu  # noqa: E402

SCHOOL_UID = os.environ.get("DRAW3D_SOLO_SCHOOL_UID", "")
OUT = ev.EVIDENCE / "debug-picker"
RAW = ev.RAW / "debug-picker"


# A headless nested KWin never routes injected XTEST/EIS input to a client (no seat focus), so xdotool
# mousemove moves the X pointer but the game never sees it (measured l6: uiMouse frozen). tmc's GUI drives
# games with XSendEvent MotionNotify straight to the window (Wine accepts send_event); reuse that.
sys.path.insert(0, str(Path.home() / "src" / "tm-ci-lease"))
from tmc_gui import X11Link  # noqa: E402

_LINK = X11Link()


class Pointer:
    def __init__(self, xenv, xid):
        self.display, self.xid = xenv["DISPLAY"], xid
        if not _LINK.can_input():
            raise SystemExit("X11Link has no libX11: cannot drive the game pointer")
        _LINK.activate(self.display, xid)

    def move(self, x, y):
        """Window-relative game pixels."""
        if not _LINK.motion(self.display, self.xid, int(x), int(y)):
            raise SystemExit(f"XSendEvent motion failed at {x},{y}")


def picker(b):
    out = b.ok("Draw3D.Status", {})
    return out.get("picker") or {}


def red_centroid(png, box=None):
    im = gates.rgb(png)
    m = (im[..., 0] > 170) & (im[..., 1] < 80) & (im[..., 2] < 80)
    if box:
        x0, y0, x1, y1 = box
        keep = m.copy()
        keep[:] = False
        keep[y0:y1, x0:x1] = m[y0:y1, x0:x1]
        m = keep
    ys, xs = m.nonzero()
    if len(xs) == 0:
        return None, 0
    return [float(xs.mean()), float(ys.mean())], int(len(xs))


def play(b, result):
    if not gates.solo_map_allowed(gates.SOLO_MAP) or not SCHOOL_UID or SCHOOL_UID not in gates.SOLO_MAP:
        raise SystemExit(f"refusing map {gates.SOLO_MAP!r} / uid {SCHOOL_UID!r}: School mode maps only")
    to_menu(b)
    pm = b.call("PlayMap", {"path": gates.SOLO_MAP, "waitMs": 30000})
    if not pm.get("success"):
        raise SystemExit(f"PlayMap failed: {pm!r}")
    gm, t0 = {}, time.monotonic()
    while time.monotonic() - t0 < 90:
        gm = b.ok("GetMode", {})
        if gm.get("mode") == "Race" and gm.get("mapUid"):
            break
        time.sleep(2.0)
    result["mode"] = gm
    if gm.get("mapUid") != SCHOOL_UID:
        to_menu(b)
        raise SystemExit(f"ABORT: live uid {gm.get('mapUid')!r} != School uid {SCHOOL_UID!r}; back to menu")
    print(f"[picker] Race on '{gm.get('mapName')}' uid {gm.get('mapUid')} == School uid")


def check_uid(b):
    gm = b.ok("GetMode", {})
    if gm.get("mapUid") != SCHOOL_UID:
        to_menu(b)
        raise SystemExit(f"ABORT: live uid {gm.get('mapUid')!r} != School uid {SCHOOL_UID!r}")
    return gm


def sweep(b, ptr, result):
    rows = []
    for i, (fx, fy) in enumerate([(0.5, 0.62), (0.3, 0.7), (0.7, 0.7), (0.4, 0.8), (0.65, 0.58), (0.2, 0.85)]):
        wx, wy = int(1920 * fx), int(1058 * fy)
        ptr.move(wx, wy)
        time.sleep(1.2)
        pk = picker(b)
        png = ev.capture(b, RAW / f"sweep-{i}.png", hide_overlay=False, stale_ok=True)[0]
        d = pk.get("diag") or {}
        hp = d.get("hitPx")
        box = None
        if hp:
            box = (max(0, int(hp[0]) - 60), max(0, int(hp[1]) - 60), int(hp[0]) + 60, int(hp[1]) + 60)
        cen, n = red_centroid(png, box)
        row = {"i": i, "pointerWin": [wx, wy], "state": pk.get("state"), "uiMouse": pk.get("uiMouse"),
               "uiScale": pk.get("uiScale"), "diag": d, "redCentroidNearHit": cen, "redPx": n,
               "png": str(png.relative_to(ev.ROOT))}
        rows.append(row)
        print(f"[picker] {i}: pointer {wx},{wy}  ui {pk.get('uiMouse')}  mousePx {d.get('mousePx')}  "
              f"sample {d.get('samplePx')}  hitPx {hp}  red {cen} ({n})  dz {d.get('dz')}  state {pk.get('state')}")
    result["sweep"] = rows


def trail(ptr, seconds):
    """A slow figure-eight over the lower (road) half of the view; ~60 Hz pointer updates."""
    t0 = time.monotonic()
    while (t := time.monotonic() - t0) < seconds:
        a = t * 2 * math.pi / 6.0
        x = 960 + 600 * math.sin(a)
        y = 700 + 160 * math.sin(2 * a)
        ptr.move(x, y)
        time.sleep(1 / 60)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--play", action="store_true")
    ap.add_argument("--sweep", action="store_true")
    ap.add_argument("--trail", type=float, default=0.0)
    a = ap.parse_args()
    b = Bridge(bridge_port())
    pid, xid, xenv = ev.lease_window()
    result = {"map": {"path": gates.SOLO_MAP, "expectedUid": SCHOOL_UID}}
    if a.play:
        play(b, result)
    result["modeBefore"] = check_uid(b)
    b.ok("ControlOverlay", {"action": "show"})  # frees the cursor in Race; the picker skips only ImGui capture
    print("[picker] enable:", b.ok("Draw3D.Status", {"picker": True}).get("picker"))
    time.sleep(1.5)
    ptr = Pointer(xenv, xid)
    if a.sweep:
        sweep(b, ptr, result)
    if a.trail > 0:
        trail(ptr, a.trail)
    result["modeAfter"] = check_uid(b)
    result["final"] = picker(b)
    OUT.mkdir(parents=True, exist_ok=True)
    ev.write_json(OUT / ("result.json" if a.sweep else "trail-result.json"), result)


if __name__ == "__main__":
    main()
