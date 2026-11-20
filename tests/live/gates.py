"""Runtime gates G0-G7 (spec 08 § Runtime gates), one function per gate.

Run on a lease only:  TM_MCP_PORT=<port> OPENPLANET_DIR=<lease OpenplanetNext> python3 tests/live/gates.py [G0 G1 ...]
Each gate performs the spec's decisive check, saves captures under docs/evidence/gates/<G>/, and appends its
result (PASS / FAIL / PARTIAL / NOT TESTED, the evidence, and D3Stats) to docs/evidence/gates.md.
Results are labelled with the spec 08 claim level (Observed / Exercised / Static).
"""
import json
import math
import sys
import threading
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from conftest import Bridge, bridge_port  # noqa: E402
import evidence as ev  # noqa: E402

import numpy as np  # noqa: E402
from PIL import Image  # noqa: E402

GATES_MD = ev.EVIDENCE / "gates.md"
OUT = ev.RAW / "gates"          # raw grabs (gitignored)
PREVIEW = ev.EVIDENCE / "gates"  # committed JPEG previews
TARGET = (768.0, 8.0, 768.0)  # the blank stadium editor's orbit target


class Result:
    def __init__(self, gate, question):
        self.gate, self.question = gate, question
        self.verdict, self.claim, self.lines, self.captures, self.stats = "NOT TESTED", "", [], [], None

    def note(self, line):
        self.lines.append(line)
        print(f"[{self.gate}] {line}")

    def md(self):
        out = [f"## {self.gate}: {self.verdict}" + (f" ({self.claim})" if self.claim else ""), "", f"*{self.question}*", ""]
        out += [f"- {line}" for line in self.lines]
        if self.captures:
            out.append("- Captures (raw, not committed): " + ", ".join(f"`{Path(c).relative_to(ev.ROOT)}`" for c in self.captures))
        if getattr(self, "previews", None):
            out.append("- Previews: " + ", ".join(f"`{Path(c).relative_to(ev.ROOT)}`" for c in self.previews))
        if self.stats is not None:
            out += ["", "```json", json.dumps(self.stats, indent=1), "```"]
        return "\n".join(out) + "\n"


def native(b):
    return ev.status(b)["native"]


def delta(a, z, keys=("drawOpportunities", "framesDrawn", "missedOpportunities", "packetsAccepted", "packetsRejected")):
    return {k: z.get(k, 0) - a.get(k, 0) for k in keys}


def scene(b, name, objects, **kw):
    req = {"scene": name, "scope": "session", "ttlSec": 900, "fade": 0, "objects": objects, "replace": True}
    req.update(kw)
    r = b.call("Draw3D.CreateScene", req)
    assert r.get("success"), r
    return r["output"]


def close(b, name):
    b.call("Draw3D.CloseScene", {"scene": name})


def camera(b, h, v=15, dist=60, target=TARGET):
    b.ok("SetEditorCamera", {"x": target[0], "y": target[1], "z": target[2], "hAngle": h, "vAngle": v, "distance": dist})


def wait_native(b, timeout_s=20):
    return ev.wait_status(b, lambda s: s["renderer"]["mode"] == "native", timeout_s, "renderer.mode native")


# ---- image measures -------------------------------------------------------------------------------------------

def rgb(path):
    return np.asarray(Image.open(path).convert("RGB")).astype(int)


def sphere_and_dot(path):
    """(native magenta sphere centroid, NanoVG green anchor-dot centroid, offset px) or None when not found."""
    im = rgb(path)
    r, g, b = im[..., 0], im[..., 1], im[..., 2]
    mag = (r > 180) & (b > 180) & (g < 90)
    ys, xs = np.nonzero(mag)
    if len(xs) < 50:
        return None
    h, w = mag.shape
    # The centroid is the projected centre only for a whole, modest disc: one touching the frame edge or larger
    # than 150 px (camera very close) is clipped, so the frame is unmeasurable rather than a misalignment.
    if xs.min() <= 1 or ys.min() <= 1 or xs.max() >= w - 2 or ys.max() >= h - 2 or xs.max() - xs.min() > 150:
        return None
    cx, cy = xs.mean(), ys.mean()
    grn = (g > 170) & (r < 120) & (b < 120)
    Y, X = np.mgrid[0:im.shape[0], 0:im.shape[1]]
    near = grn & ((X - cx) ** 2 + (Y - cy) ** 2 < 40 ** 2)
    gy, gx = np.nonzero(near)
    if len(gx) == 0:
        return None
    i = ((gx - cx) ** 2 + (gy - cy) ** 2).argmin()
    dot = near & ((X - gx[i]) ** 2 + (Y - gy[i]) ** 2 <= 9)
    dy, dx = np.nonzero(dot)
    return (cx, cy), (dx.mean(), dy.mean()), float(math.hypot(dx.mean() - cx, dy.mean() - cy))


# ---- gates ---------------------------------------------------------------------------------------------------

def g1(b):
    res = Result("G1", "Does the native draw stay aligned with the snapshot camera during fast motion, and do frames get their packet?")
    d = OUT / "G1"
    tx, ty, tz = TARGET
    scene(b, "t14-g1", [
        {"id": "ball", "kind": "sphere", "center": [tx + 30, ty + 5, tz], "radiusM": 1.5, "color": "#FF00FF", "outlinePx": 0},
        {"id": "note", "kind": "callout", "text": "G1", "anchor": {"object": "ball"}, "target": {"offsetPx": [60, -60]},
         "color": "#00FF00"}])
    camera(b, 0)
    wait_native(b)
    time.sleep(1.0)
    # Orbit the camera about the sphere-centred target at 90 deg/s (steps every 50 ms), grabbing mid-motion.
    stop = threading.Event()
    state = {"h": 0.0}

    def orbit():
        t0 = time.monotonic()
        while not stop.is_set():
            state["h"] = (time.monotonic() - t0) * 90.0
            # Orbit the target; the sphere sits 30 m abeam, so it sweeps across the screen (spec 08 G1).
            camera(b, state["h"] % 360, v=10, dist=80)
            time.sleep(0.05)

    overlay_was = b.ok("ControlOverlay", {"action": "get"})["state"]["shown"]
    b.ok("ControlOverlay", {"action": "hide"})
    th = threading.Thread(target=orbit, daemon=True)
    th.start()
    time.sleep(0.8)
    offsets, shots = [], []
    try:
        seen = set()
        for i in range(16):
            p = ev.capture(b, d / f"orbit-{i:02d}.png", hide_overlay=False)[0]
            shots.append(p)
            m = sphere_and_dot(p)
            if m and (round(m[0][0]), round(m[0][1])) in seen:
                res.note(f"orbit capture {i:02d}: duplicate frame (same sphere position as an earlier grab); not counted")
                continue
            if m:
                seen.add((round(m[0][0]), round(m[0][1])))
                offsets.append(m[2])
                res.note(f"orbit capture {i:02d} at h≈{state['h'] % 360:.0f}°: sphere {m[0][0]:.1f},{m[0][1]:.1f} "
                         f"dot {m[1][0]:.1f},{m[1][1]:.1f} offset {m[2]:.2f} px")
            else:
                res.note(f"orbit capture {i:02d}: not measurable (sphere off-screen, clipped by the frame, or too close)")
    finally:
        stop.set()
        th.join(timeout=2)
        if overlay_was:
            b.ok("ControlOverlay", {"action": "show"})
    res.captures += shots
    res.previews = [ev.preview(p, PREVIEW / "G1" / (p.stem + ".jpg")) for p in shots[:16:5]]
    # Packet freshness over 3000 steady frames with the scene visible (counters as a delta; idle frames with
    # nothing published are not opportunities the spec measures).
    camera(b, 90, v=10, dist=80)  # steady: the sphere on screen
    time.sleep(1.0)
    a = native(b)
    t0 = time.monotonic()
    while native(b)["drawOpportunities"] - a["drawOpportunities"] < 3000 and time.monotonic() - t0 < 180:
        time.sleep(2)
    z = native(b)
    dd = delta(a, z)
    rate = dd["missedOpportunities"] / max(1, dd["drawOpportunities"])
    res.note(f"steady window: {dd} → missed rate {rate:.5f} (budget < 1/500 = 0.002) over {time.monotonic() - t0:.0f} s")
    xs = [float(l.split("sphere ")[1].split(",")[0]) for l in res.lines if "sphere " in l and "offset" in l]
    spread = (max(xs) - min(xs)) if xs else 0.0
    res.note(f"sphere screen-x spread across orbit captures: {spread:.0f} px (must move for the check to mean anything)")
    worst = max(offsets) if offsets else None
    res.note(f"offsets measured {len(offsets)}/16 distinct frames, worst {worst:.2f} px (budget ≤ 2 px at 1080p)" if offsets else "no offsets measured")
    ok_align = bool(offsets) and worst <= 2.0 and len(offsets) >= 6 and spread >= 200
    ok_fresh = dd["drawOpportunities"] >= 3000 and rate < 1 / 500
    res.verdict = "PASS" if ok_align and ok_fresh else "FAIL"
    res.claim = "Observed"
    res.stats = {"window": dd, "final": z}
    close(b, "t14-g1")
    return res


GATES = {"G1": g1}


def main(names):
    b = Bridge(bridge_port())
    results = []
    for n in names or list(GATES):
        results.append(GATES[n](b))
    with open(GATES_MD, "a") as f:
        for r in results:
            f.write("\n" + r.md())
    for r in results:
        print(r.gate, r.verdict)


if __name__ == "__main__":
    main(sys.argv[1:])
