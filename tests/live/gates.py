"""Runtime gates G0-G7 (spec 08 § Runtime gates), one function per gate.

Run on a lease only:  TM_MCP_PORT=<port> OPENPLANET_DIR=<lease OpenplanetNext> python3 tests/live/gates.py [G0 G1 ...]
Each gate performs the spec's decisive check, saves captures under docs/evidence/gates/<G>/, and appends its
result (PASS / FAIL / PARTIAL / NOT TESTED, the evidence, and D3Stats) to docs/evidence/gates.md.
Results are labelled with the spec 08 claim level (Observed / Exercised / Static).
"""
import json
import math
import os
import sys
import threading
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from conftest import Bridge, bridge_port  # noqa: E402
import evidence as ev  # noqa: E402

import gallery_hyperz as gh  # noqa: E402
# gallery_native reads gates.TARGET at import; defer it until this module is initialised (circular import).
import numpy as np  # noqa: E402
from PIL import Image, ImageFilter  # noqa: E402

GATES_MD = ev.EVIDENCE / "gates.md"
OUT = ev.RAW / "gates"          # raw grabs (gitignored)
PREVIEW = ev.EVIDENCE / "gates"  # committed JPEG previews
TARGET = (768.0, 8.0, 768.0)  # the blank stadium editor's orbit target

import gallery_native as gn  # noqa: E402  (after TARGET: gallery_native reads gates.TARGET at import)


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
    req = {"scene": name, "scope": "session", "ttlSec": 900, "fade": 0, "objects": objects, "replace": True,
           "layer": "overlay"}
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


def magenta(im):
    r, g, b = im[..., 0], im[..., 1], im[..., 2]
    return (r > 100) & (b > 100) & (g < 70) & (abs(r - b) < 60)


def project(b, pts):
    return b.ok("Draw3D.Project", {"points": pts})["points"]


def settled(b, out, expect_mark=None, settle_s=4.0, stale_ok=False):
    """A window grab after the capture path has caught up. Wine/X window grabs lag scene changes by up to ~3 s
    (seen live: the native counters switch at once, yet a grab 1.5 s later shows the previous state), so wait, grab
    twice, and require the two to agree; with expect_mark, also require the magenta mark's presence to match."""
    time.sleep(settle_s)
    for attempt in range(4):
        p1 = ev.capture(b, out.with_name(out.stem + f"-a{attempt}" + out.suffix), stale_ok=stale_ok)[0]
        p2 = ev.capture(b, out, stale_ok=stale_ok)[0]
        m1, m2 = int(magenta(rgb(p1)).sum()), int(magenta(rgb(p2)).sum())
        agree = abs(m1 - m2) <= max(50, 0.02 * max(m1, m2))
        if agree and (expect_mark is None or (m2 > 200) == expect_mark):
            return p2
        time.sleep(2.0)
    raise AssertionError(f"capture never settled for {out.name} (magenta {m1} vs {m2}, expected mark {expect_mark})")


def static_view(b):
    camera(b, 45, v=30, dist=60)
    time.sleep(1.0)


def g0(b):
    res = Result("G0", "Can D3_DrawNow() from Render() produce correct pixels, inside the game's Present?")
    d = OUT / "G0"
    tx, ty, tz = TARGET
    lo, hi = [tx - 6, ty, tz - 6], [tx + 6, ty + 8, tz + 6]
    route = [[tx - 20, ty + 1, tz + 14], [tx, ty + 3, tz + 18], [tx + 20, ty + 1, tz + 14]]
    static_view(b)
    scene(b, "t14-g0", [
        {"id": "box", "kind": "box", "min": lo, "max": hi, "color": "#FF00FF", "fill": {"opacity": 1}},
        {"id": "route", "kind": "path", "points": route, "color": "#00FF00", "stroke": {"style": "screen", "widthPx": 6}}])
    wait_native(b)
    shot = settled(b, d / "static.png", expect_mark=True)
    res.captures.append(shot)
    res.previews = [ev.preview(shot, PREVIEW / "G0" / "static.jpg")]
    im = rgb(shot)
    # Camera alignment: the box's eight projected corners bound its magenta pixels (outline/AA slack 4 px).
    corners = [[x, y, z] for x in (lo[0], hi[0]) for y in (lo[1], hi[1]) for z in (lo[2], hi[2])]
    px = np.array([p["px"] for p in project(b, corners)])
    ys, xs = np.nonzero(magenta(im))
    want = (px[:, 0].min(), px[:, 1].min(), px[:, 0].max(), px[:, 1].max())
    got = (xs.min(), ys.min(), xs.max(), ys.max()) if len(xs) else None
    box_err = max(abs(a - c) for a, c in zip(want, got)) if got else 1e9
    res.note(f"box: projected corner bounds {tuple(round(v, 1) for v in want)}, magenta pixel bounds {got}, "
             f"worst edge error {box_err:.1f} px (budget 4 px), {len(xs)} px")
    # The path: green pixels within 5 px of each projected vertex.
    g = im[..., 1]
    grn = (g > 170) & (im[..., 0] < 120) & (im[..., 2] < 120)
    gy, gx = np.nonzero(grn)
    path_err = []
    for p in project(b, route):
        path_err.append(float(np.hypot(gx - p["px"][0], gy - p["px"][1]).min()) if len(gx) else 1e9)
    res.note(f"path: nearest green pixel to each projected vertex {[round(e, 1) for e in path_err]} px (budget 5 px)")
    # No flicker over 600 frames: every opportunity draws, and the box covers the same pixels in each grab.
    a = native(b)
    counts = []
    overlay_was = b.ok("ControlOverlay", {"action": "get"})["state"]["shown"]
    b.ok("ControlOverlay", {"action": "hide"})
    time.sleep(3.0)  # held hidden for the series: the grab path lags state changes by up to ~3 s
    for i in range(8):
        p = ev.capture(b, d / f"steady-{i}.png", hide_overlay=False)[0]
        counts.append(int(magenta(rgb(p)).sum()))
    if overlay_was:
        b.ok("ControlOverlay", {"action": "show"})
    t0 = time.monotonic()
    while native(b)["drawOpportunities"] - a["drawOpportunities"] < 600 and time.monotonic() - t0 < 60:
        time.sleep(1)
    z = native(b)
    dd = delta(a, z)
    spread = (max(counts) - min(counts)) / max(1, max(counts))
    res.note(f"600-frame window: {dd}; box pixel counts across 8 grabs {counts} (spread {spread:.4f}, budget 0.01)")
    res.note(f"wrongThreadCalls {z.get('wrongThreadCalls')} (must be 0: every D3_* call on the one owner thread)")
    res.note("game state unchanged: the per-path sentinel check is native `state_restore_sentinels` (G2) and the live "
             "empty-packet diff (G2); see G2")
    nested = z.get("presentNested")
    names = {0: "unknown", 1: "yes", 2: "no"}
    if nested is None:
        res.note("nested inside Present: NOT OBSERVED (this DLL is ABI 1.0, without D3Stats.presentNested)")
    else:
        res.note(f"nested inside Present (DEV diagnostic, first D3_DrawNow of the binding, a return address inside the "
                 f"swapchain's Present-slot routine): {names.get(int(nested), nested)}; drawThreadId "
                 f"{int(z.get('drawThreadId', 0))}; binds {int(z.get('binds', 0))}")
    ok = (got is not None and box_err <= 4 and max(path_err) <= 5 and dd["drawOpportunities"] >= 600
          and dd["missedOpportunities"] == 0 and dd["framesDrawn"] == dd["drawOpportunities"] and spread <= 0.01
          and z.get("wrongThreadCalls") == 0)
    if not ok:
        res.verdict = "FAIL"
    elif nested == 1 and z.get("drawThreadId"):
        res.verdict = "PASS"
    elif nested == 2:
        res.verdict = "FAIL"
    else:
        res.verdict = "PARTIAL"
    res.claim = "Observed" if res.verdict != "PARTIAL" else "Observed (pixels, alignment, thread, steadiness); nesting not observed"
    res.stats = {"window": dd, "final": z}
    close(b, "t14-g0")
    return res


def g2(b):
    """Up to 3 attempts: an attempt is void (not a pass) when the game's own UI changed state mid-run (the editor's
    hover/ghost block or block palette, driven by the pointer resting over the lease window; seen live as whole
    widgets appearing or vanishing, > 32 LSB). A leaked render state shifts colours; it does not redraw widgets."""
    for attempt in range(3):
        res = g2_attempt(b, attempt)
        if res.verdict != "VOID":
            return res
    res.verdict = "FAIL"
    res.note("three attempts were void (the game's UI kept changing state); no verdict from pixels")
    return res


def g2_attempt(b, attempt):
    res = Result("G2", "Is all context state restored?")
    res.note(f"attempt {attempt + 1}")
    d = OUT / "G2" / f"try{attempt}"
    log = OUT / "G2" / "native-render.log"
    tail = log.read_text().strip().splitlines()[-6:] if log.exists() else []
    passed = any("state_restore_sentinels PASS" in l for l in log.read_text().splitlines()) if log.exists() else False
    res.note(f"per path (native render test, WARP under isolated Wine, `just native-render`): "
             f"state_restore_sentinels {'PASS' if passed else 'MISSING'}; {[l for l in tail if 'PASSED' in l]}")
    static_view(b)
    time.sleep(1.5)  # any previous scene's single empty packet is long drawn
    # The game's own 3D view is not static (cloud shadows and sky change between scene-free grabs by up to 255 LSB),
    # so the comparison runs over the pixels that are identical (<= 1 LSB) in scene-free grabs taken before AND after:
    # mostly the game's UI, which it redraws every frame with its own pipeline after any state our pass could leak.
    # Interleaved A B A B A B A A A grabs. A: no scene; D3_DrawNow claims no packet and returns before touching any
    # state, so A is the game's own frame. B: a small real mark, so every frame runs the full pass with its state
    # save/restore (framesDrawn advances; a culled packet with no vertices would return early and prove nothing).
    # The game's 3D view is not static (cloud shadows, sky, stadium screens: up to 255 LSB between A grabs), so B is
    # compared only over pixels the 3D view cannot influence (below). The mark's box (+16 px) is excluded.
    tx, ty, tz = TARGET
    mark_obj = [{"id": "dot", "kind": "sphere", "center": [tx, ty + 2, tz], "radiusM": 1, "color": "#FF00FF", "outlinePx": 0}]
    As, Bs, windows = [], [], []
    for k in range(9):  # A B A B A B A, then two more A frames to sample the UI's own +-1 LSB range
        if k % 2 and k < 7:
            scene(b, "t14-g2", mark_obj)
            time.sleep(1.0)
            a = native(b)
            Bs.append(settled(b, d / f"B-{k}.png", expect_mark=True))
            windows.append(delta(a, native(b)))
            close(b, "t14-g2")  # the single empty packet, then nothing
        else:
            As.append(settled(b, d / f"A-{k}.png", expect_mark=False))
    # Pixels the 3D view cannot influence: also identical in A grabs from two other camera angles. These are the
    # game's opaque UI, drawn every frame by its own pipeline after anything our pass could leave behind. (Its
    # translucent panels show the drifting grass through them, so they are excluded by this test too.)
    Ar = []
    for h in (135, 225):
        camera(b, h, v=30, dist=60)
        Ar.append(settled(b, d / f"A-rot{h}.png", expect_mark=False))
    static_view(b)
    z = native(b)
    res.captures += As + Bs + Ar
    res.previews = [ev.preview(Bs[0], PREVIEW / "G2" / "B-pass-every-frame.jpg")]
    A = [rgb(p) for p in As]
    stable = np.ones(A[0].shape[:2], bool)
    for x in A[1:] + [rgb(p) for p in Ar]:
        stable &= np.abs(x - A[0]).max(axis=2) <= 1
    ys, xs = np.nonzero(magenta(rgb(Bs[0])))
    mark = np.zeros_like(stable)
    if len(xs):
        mark[max(0, ys.min() - 16):ys.max() + 17, max(0, xs.min() - 16):xs.max() + 17] = True
    # Erode by 4 px (and drop a 4 px frame border): coincidentally equal 3D pixels and the edges of translucent
    # panels survive the equality test as specks; solid UI interiors survive erosion.
    eroded = np.asarray(Image.fromarray(((stable & ~mark) * 255).astype("uint8")).filter(ImageFilter.MinFilter(9))) > 0
    eroded[:4], eroded[-4:], eroded[:, :4], eroded[:, -4:] = False, False, False, False
    cmp = eroded
    res.note(f"compared pixels: {int(cmp.sum())} ({cmp.mean() * 100:.1f}% of the frame): identical across {len(A)} A "
             f"grabs at this view and 2 at other camera angles, eroded 4 px (the opaque game UI), mark box excluded")
    # Budget per pixel: B within 1 LSB of the range the scene-free A frames themselves span at that pixel (the
    # game's UI varies by +-1 LSB frame to frame; seen live). A state leak would shift whole UI elements.
    # The reference set is this run's A frames plus every earlier scene-free grab of this exact view (capture record
    # with no scenes, same camera); a single run's A frames undersample the UI's rare +-1 LSB states (seen live: a
    # pixel at (28,30,28) in 4 of 43 scene-free grabs, (30,30,28) otherwise).
    ref = list(A)
    cam0 = json.loads((d / "A-0.json").read_text())["before"]["camera"]
    for j in sorted(OUT.rglob("*.json")):
        png = j.with_suffix(".png")
        try:
            rec = json.loads(j.read_text())
        except (OSError, ValueError):
            continue
        if png in As or not png.exists() or (rec.get("scenesBefore") or {}).get("scenes") != [] \
                or (rec.get("scenesAfter") or {}).get("scenes") != []:
            continue
        cam = (rec.get("before") or {}).get("camera") or {}
        if cam.get("position") != cam0.get("position") or cam.get("projection") != cam0.get("projection"):
            continue
        im = rgb(png)
        if im.shape == A[0].shape:
            ref.append(im)
    res.note(f"reference: {len(A)} A frames of this run + {len(ref) - len(A)} earlier scene-free grabs of the same view")
    stack = np.stack(ref)
    lo, hi = stack.min(axis=0) - 1, stack.max(axis=0) + 1
    diffs, out, excess = [], [], []
    for p in Bs:
        P = rgb(p)
        over = np.maximum(lo - P, P - hi).max(axis=2)  # > 0: outside [min_A - 1, max_A + 1]
        D = np.abs(P - A[0]).max(axis=2)
        diffs.append(int(D[cmp].max()))
        out.append(int((over[cmp] > 0).sum()))
        excess.append(int(over[cmp].max()))
        res.note(f"{p.name}: max |diff| vs A-0 {diffs[-1]} LSB ({int((D[cmp] > 1).sum())} px over 1 LSB); "
                 f"{out[-1]} px outside the A frames' own range ± 1 LSB (max excess {int(over[cmp].max())} LSB)")
    for w in windows:
        res.note(f"B window counters: {w}")
    dpass = windows[0]
    if max(excess) > 32:
        res.verdict = "VOID"
        res.note(f"void: a B frame differs from every scene-free reference by up to {max(excess)} LSB (a game UI state "
                 "change, e.g. the editor ghost block or palette); retrying")
        return res
    ok = passed and all(w["framesDrawn"] > 30 for w in windows) and cmp.sum() > 20000 and max(out) == 0
    diffs = {"maxVsA0": diffs, "pxOutsideARange": out}
    res.note("R39 parked gaps stay parked (not re-tested here).")
    res.verdict = "PASS" if ok else "FAIL"
    res.claim = "Observed (live, over the static pixels) + Exercised (per-path sentinels)"
    res.stats = {"passWindow": dpass, "final": z, "comparedPixels": int(cmp.sum()), "maxDiffLsb": diffs}
    return res


def g3(b):
    res = Result("G3", "Do callouts appear above native marks?")
    d = OUT / "G3"
    tx, ty, tz = TARGET
    static_view(b)
    objs = [{"id": "ball", "kind": "sphere", "center": [tx, ty + 4, tz], "radiusM": 6, "color": "#FF00FF", "outlinePx": 0},
            {"id": "note", "kind": "callout", "text": "G3 pill over the sphere", "anchor": {"object": "ball"},
             "color": "#00FF00"}]
    objs[1]["visible"] = False
    scene(b, "t14-g3", objs)
    wait_native(b)
    c = project(b, [[tx, ty + 4, tz]])[0]["screen"]
    objs[1]["target"] = {"screen": c}  # the pill sits on the sphere's projected centre
    scene(b, "t14-g3", objs)
    without = settled(b, d / "no-pill.png", expect_mark=True)
    objs[1]["visible"] = True
    scene(b, "t14-g3", objs)
    with_pill = settled(b, d / "pill.png", expect_mark=True)
    close(b, "t14-g3")
    res.captures += [with_pill, without]
    res.previews = [ev.preview(with_pill, PREVIEW / "G3" / "pill.jpg")]
    A, N = rgb(with_pill), rgb(without)
    sphere = magenta(N)
    # The pill fill is translucent dark: over the sphere it darkens magenta (233,0,233) to about (107,5,108). If the
    # native sphere were drawn above the pill, those pixels would keep the sphere's brightness.
    dark = sphere & (A.max(axis=2) < 0.6 * N.max(axis=2))
    res.note(f"sphere pixels without the callout {int(sphere.sum())}; with it, {int(dark.sum())} of them are darkened "
             f"below 60% by the pill fill drawn over the sphere")
    ok = sphere.sum() > 2000 and dark.sum() > 300
    res.verdict = "PASS" if ok else "FAIL"
    res.claim = "Observed"
    res.stats = {"final": native(b)}
    return res


def g5(b):
    """Map epoch transitions (spec 04 § Lifetimes). Each step places a map-scoped marker scene, performs the
    transition, and asks GetScene whether it survived. Maps are saved only under Maps/t14-g5/."""
    res = Result("G5", "Does the map epoch behave as specified?")
    folder = "t14-g5"
    rows = []

    def epoch():
        return ev.status(b)["mapEpoch"]

    def mark(tag):
        r = b.call("Draw3D.CreateScene", {"scene": "g5-" + tag, "scope": "map", "ttlSec": 900, "fade": 0, "replace": True,
                                          "objects": [{"id": "m", "kind": "sphere", "center": list(TARGET), "radiusM": 1}]})
        assert r.get("success"), r

    def alive(tag):
        r = b.call("Draw3D.GetScene", {"scene": "g5-" + tag})
        return bool(r.get("success"))

    def wait_editor():
        b.call("WaitUntil", {"condition": "editorReady", "timeoutMs": 60000})
        time.sleep(1.5)

    def step(tag, what, expect_kept, action):
        mark(tag)
        e0 = epoch()
        detail = action()
        time.sleep(1.0)
        kept, e1 = alive(tag), epoch()
        ok = kept == expect_kept
        rows.append((what, "kept" if expect_kept else "cleared", "kept" if kept else "cleared", e0, e1, ok, detail))
        res.note(f"{what}: expected {'kept' if expect_kept else 'cleared'}, got {'kept' if kept else 'cleared'} "
                 f"(mapEpoch {e0} → {e1}){' — ' + detail if detail else ''} {'OK' if ok else 'MISMATCH'}")
        close(b, "g5-" + tag)
        return ok

    def save(name):
        return b.call("SaveMapAs", {"name": name, "folder": folder})

    def unsaved_away(call, payload):
        r = b.call(call, payload)
        out = r.get("output") or {}
        if not r.get("success") and "DIALOG" in json.dumps(r):
            b.call("SaveMapFlow", {"save": False})
            r = b.call(call, payload)
        return r

    # Start: a fresh unsaved stadium map in the editor.
    unsaved_away("EditNewMap", {"vista": "stadium155-day"})
    wait_editor()

    # 1. Editor → test-drive → editor: kept.
    def test_drive():
        r = b.call("ControlValidation", {"action": "testFromCoord", "x": 24, "y": 9, "z": 24, "dir": "North", "waitMs": 20000})
        started = (r.get("output") or {}).get("playgroundStarted")
        time.sleep(3.0)
        mid = alive("drive")
        b.call("ControlValidation", {"action": "requestLeavePlayground"})
        wait_editor()
        return f"playgroundStarted={started}, alive during the drive={mid}"
    step("drive", "editor → test-drive → editor", True, test_drive)

    # 2. First save of the new map: kept.
    def first_save():
        r = save("g5-a")
        return f"saved={json.dumps((r.get('output') or {}).get('saved', r.get('success')))}"
    step("save", "first save of a new map", True, first_save)

    # 3. A replacement unsaved map (EditNewMap from the editor): cleared.
    def replace_new():
        unsaved_away("EditNewMap", {"vista": "stadium155-day"})
        wait_editor()
        return ""
    step("newmap", "replacement unsaved map", False, replace_new)
    save("g5-b")
    wait_editor()

    # 4. Switching maps (open g5-a while g5-b is open): cleared.
    def switch():
        unsaved_away("OpenMapInEditor", {"path": f"{folder}/g5-a.Map.Gbx", "waitMs": 3000})
        wait_editor()
        return f"mode {b.ok('GetMode', {}).get('mode')}"
    step("switch", "switching maps (g5-b → g5-a)", False, switch)

    # 5. The same map reopened directly (same UID, no menu visit): cleared.
    def reopen_same():
        unsaved_away("OpenMapInEditor", {"path": f"{folder}/g5-a.Map.Gbx", "waitMs": 3000})
        wait_editor()
        return "OpenMapInEditor on the open map's own file"
    step("reload", "same-UID reload without a menu visit", False, reopen_same)

    # 6. The same map reopened from the menu: cleared.
    def via_menu():
        r = unsaved_away("BackToMainMenu", {})
        b.call("WaitUntil", {"condition": "mode", "want": "Menu", "timeoutMs": 30000})
        mid = alive("menu")
        unsaved_away("OpenMapInEditor", {"path": f"{folder}/g5-a.Map.Gbx", "waitMs": 3000})
        wait_editor()
        return f"alive at the menu={mid}"
    step("menu", "same map reopened from the menu", False, via_menu)

    # Leave the lease where the other gates expect it: a blank stadium map in the editor.
    unsaved_away("EditNewMap", {"vista": "stadium155-day"})
    wait_editor()
    ok = all(r[5] for r in rows) and len(rows) == 6
    res.verdict = "PASS" if ok else "FAIL"
    res.claim = "Observed"
    res.stats = {"transitions": [dict(zip(("transition", "expected", "got", "epochBefore", "epochAfter", "ok", "detail"), r))
                                 for r in rows]}
    return res


def g4(b):
    """Owner attribution (spec 08 G4): rerun the T13 live checks on the current build and record them."""
    import subprocess
    res = Result("G4", "Does Meta::ExecutingPlugin() inside an export identify the caller?")
    log = OUT / "G4" / "pytest.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    r = subprocess.run([sys.executable, "-B", "-m", "pytest", "-q", "-p", "no:cacheprovider", "-rA",
                        str(ev.ROOT / "tests/live/test_parity.py"), str(ev.ROOT / "tests/live/test_lifecycle.py")],
                       capture_output=True, text=True, cwd=ev.ROOT)
    log.write_text(r.stdout + r.stderr)
    tail = [l for l in r.stdout.splitlines() if " passed" in l or " failed" in l][-1:]
    passed = {l.split("::")[-1].split()[0] for l in r.stdout.splitlines() if l.startswith("PASSED ")}
    need = {"test_owner_is_the_consumer": "owner is plugin:draw3d-consumer; MCP sees no_such_scene for the same name; "
                                          "the consumer's worker runs as draw3d-consumer (R66 own-context dispatch)",
            "test_g4_two_consumers_same_name_stay_separate": "two consumers, one name, two scenes; typed exports attribute "
                                                             "alike; unloading consumer-b removes only its scenes within 1 s",
            "test_builders_produce_valid_objects": "typed builders run inside the consumer"}
    for t, what in need.items():
        res.note(f"{'PASS' if t in passed else 'FAIL'} {t}: {what}")
    parity = sorted(t for t in passed if t.startswith("test_export_matches_mcp"))
    res.note(f"every scene operation through the exports (parity corpus): {len(parity)} cases passed; owner differs by design")
    res.note(f"run on the current DEV build: {tail[0] if tail else r.stdout[-200:]} (log `{log.relative_to(ev.ROOT)}`)")
    ok = r.returncode == 0 and all(t in passed for t in need) and len(parity) > 0
    res.verdict = "PASS" if ok else "FAIL"
    res.claim = "Observed"
    return res


def g6(b):
    """.op install on a clean data folder (spec 08 G6). Runs only with G6_ALLOW_INSTALL=1 on a lease whose data
    folder had no copy of this pack (a fresh overlay): it unloads and moves away any staged folder copy, installs
    tm-mcp-pack-3d.op (from build.sh release-check), loads it, and reads Status. Otherwise: not tested."""
    import os
    import shutil
    res = Result("G6", "Can a .op install load its bundled DLL?")
    op = ev.ROOT / "tm-mcp-pack-3d.op"
    if os.environ.get("G6_ALLOW_INSTALL") != "1" or not op.exists():
        res.note("not tested: would disturb the owner's install. The decisive check needs a zip install on a clean "
                 "data folder (a fresh lease overlay with G6_ALLOW_INSTALL=1 and a release-check .op).")
        res.note("fallback per spec 08 until tested: folder installs only (documented).")
        res.verdict = "NOT TESTED"
        return res
    plugins = Path(os.environ["OPENPLANET_DIR"]) / "Plugins"
    folder = plugins / "tm-mcp-pack-3d"
    b.call("ControlPlugin", {"action": "unload", "id": "tm-mcp-pack-3d"})
    time.sleep(3)
    if folder.exists():
        parked = plugins.parent / "g6-parked-folder-install"
        shutil.rmtree(parked, ignore_errors=True)
        shutil.move(str(folder), str(parked))
        res.note(f"staged folder copy moved out of Plugins/ to {parked.name} (lease overlay only)")
    dest = plugins / op.name
    shutil.copyfile(op, dest)
    import zipfile
    with zipfile.ZipFile(op) as z:
        names = z.namelist()
    res.note(f"installed {op.name} ({op.stat().st_size} bytes; bin entries: {[n for n in names if n.startswith('bin/')]})")
    r = b.call("ControlPlugin", {"action": "load", "id": "tm-mcp-pack-3d"})
    res.note(f"load: success {r.get('success')}")
    time.sleep(6)
    static_view(b)
    scene(b, "t14-g6", [{"id": "s", "kind": "sphere", "center": list(TARGET), "radiusM": 3, "color": "#FF00FF", "outlinePx": 0}])
    try:
        st = ev.wait_status(b, lambda s: s["renderer"]["mode"] == "native", 40, "native")
        ok = True
    except AssertionError:
        st, ok = ev.status(b), False
    res.note(f"Status renderer {st['renderer']}; build {st['build']}; images {st['images']}")
    if ok:
        shot = settled(b, OUT / "G6" / "op-native.png", expect_mark=True)
        res.captures.append(shot)
        res.previews = [ev.preview(shot, PREVIEW / "G6" / "op-native.jpg")]
    close(b, "t14-g6")
    res.verdict = "PASS" if ok else "FAIL"
    res.claim = "Observed"
    res.stats = {"status": st}
    return res


# ---- world-layer gates (R77/T17, spec 08 § World-layer gates) ------------------------------------------------
# The scene geometry is the probe's (gallery-hyperz report): the blank stadium editor's StructureBase
# pillar (x 768-800, z 768-800) and DecoWallBase wall (z 832-864), a magenta world box straddling the
# pillar, and the editor camera the probe's stills used. The cut-edge metric is gallery_hyperz's
# boundary_offsets (hole edge vs the block's colour silhouette on the same scanlines).

# Wider than the pillar (x 768-800) and just behind it, so the pillar cuts a measurable hole.
G8_BOX = {"id": "m", "kind": "box", "min": [744, 9, 808], "max": [824, 20, 822], "color": "#FF00FF",
          "fill": {"opacity": 1}}


GALLERY_MAP = "MCP/gn-gallery.Map.Gbx"
# gn-gallery itself reverts to Menu ~0.5 s after PlayMap (embedded items; observed on the lease), so the
# solo context needs another map. It MUST be an Openplanet School mode map. Never an official campaign,
# Training or TOTD map or a local copy: a copy keeps the official UID, and automated runs have submitted
# leaderboard times (Max's rule, 2026-11-21). Unset, the solo step is skipped as not tested.
SOLO_MAP = os.environ.get("DRAW3D_SOLO_SCHOOL_MAP", "")


def solo_map_allowed(path):
    """An allowlist, not a denylist: the file name must start with School_ and carry no official-map marker
    (a renamed campaign copy keeps the official UID, so a name check alone cannot prove a map safe; the
    School_ prefix is the convention for the Openplanet School mode maps)."""
    name = os.path.basename(path or "")
    low = name.lower()
    return name.startswith("School_") and not any(m in low for m in ("campaign", "training", "totd", "track of the day"))


def ensure_gallery(b, g7m):
    """Put the lease in the gn-gallery editor — the map carrying the pillar/wall fixtures the strict
    cut-edge metric frames (StructureBase pillar grid (24,9..12,24), DecoWallBase at z 26)."""
    mode = b.ok("GetMode", {})["mode"]
    if mode != "MapEditor":  # exact: MapEditor_Test cannot take SetEditorCamera
        b.call("ControlValidation", {"action": "requestLeavePlayground"})
        t0 = time.monotonic()
        while time.monotonic() - t0 < 60 and b.ok("GetMode", {})["mode"] in ("Race", "Loading", "MapEditor_Test"):
            time.sleep(2.0)
    # T16: OpenMapInEditor only queues (success even for a missing file), so stage the committed fixture
    # into a fresh prefix's Maps dir before opening it.
    import fixture_map
    maps = fixture_map.user_maps_dir()
    if maps is not None and not (maps / GALLERY_MAP).is_file():
        fixture_map.stage_gallery(print)
    r = b.call("OpenMapInEditor", {"path": GALLERY_MAP, "waitMs": 3000})
    if not r.get("success") and "DIALOG" in json.dumps(r):
        b.call("SaveMapFlow", {"save": False})
        r = b.call("OpenMapInEditor", {"path": GALLERY_MAP, "waitMs": 3000})
    if not r.get("success"):
        # T18: the map is reproducible now - the committed fixture first (fixture_map.stage_gallery),
        # a bridge build second (fixture_map.build_gallery) - then open it again.
        import fixture_map
        fixture_map.ensure_gallery_map(b, print)
        r = b.call("OpenMapInEditor", {"path": GALLERY_MAP, "waitMs": 3000})
    if not r.get("success"):
        raise AssertionError(f"OpenMapInEditor {GALLERY_MAP} failed: {r!r}")
    t0 = time.monotonic()
    while time.monotonic() - t0 < 60 and b.ok("GetMode", {})["mode"] != "MapEditor":
        time.sleep(2.0)
    b.call("WaitUntil", {"condition": "editorReady", "timeoutMs": 60000})
    time.sleep(2.0)


def world_scene(b, name, objects):
    return scene(b, name, objects, layer="world")


def g7_module():
    """g7.py reads SOAK_S from sys.argv at import; strip our gate names first."""
    saved = sys.argv[1:]
    sys.argv = [sys.argv[0]] + [a for a in saved if a.lstrip("-").isdigit()]
    import g7 as g7m
    sys.argv = [sys.argv[0]] + saved
    return g7m


def world_status(b):
    s = ev.status(b)
    lw = (s.get("layers") or {}).get("world") or {}
    n = s.get("native") or {}
    return lw, n, s


def subpx_offsets(f):
    """gallery_hyperz.boundary_offsets with the magenta edge at the 50 % crossing of magenta-ness
    ((r+b)/2 - g) instead of the binary mask, cancelling the mask's ~1 px inward AA bias (the probe
    report quantified the binary detector's edge bias; the 50 % crossing tracks the true edge)."""
    mag = ((f[..., 0] - f[..., 1]) + (f[..., 2] - f[..., 1])) // 2
    strong = mag > 120
    band = np.nonzero(strong.sum(axis=1) > 150)[0]
    if len(band) < 20:
        return None
    top = int(band.min())
    pm = gh.pillar_mask(f)
    gaps = [((s0 + e0) / 2) for s0, e0 in gh.runs(~strong[top + 6])
            if 6 <= e0 - s0 <= 300 and s0 > 0 and e0 < f.shape[1]]
    if not gaps:
        return None
    out = []
    for c in gaps:
        lines = []
        for side in (0, 1):
            ys, xs = [], []
            for y in range(top - 22, top - 6):
                e = gh.edge_at(pm[y], c, side)
                if e is not None:
                    ys.append(y)
                    xs.append(e)
            if len(ys) < 8:
                break
            ys, xs = np.array(ys), np.array(xs)
            fit = np.polyfit(ys, xs, 1)
            keep = np.abs(np.polyval(fit, ys) - xs) <= 1.5
            if keep.sum() < 8:
                break
            lines.append(np.polyfit(ys[keep], xs[keep], 1))
        if len(lines) < 2:
            continue
        offs = ([], [])
        for y in range(top + 4, top + 12):
            row = mag[y].astype(float)
            lo, hi = 2.0, 101.0  # the 50 % crossing between backdrop and full magenta
            trans = []
            for x in range(1, len(row)):
                a, b = row[x - 1], row[x]
                if abs(b - a) > 30:
                    if (a - lo) * (b - lo) <= 0:
                        trans.append(x - 1 + (lo - a) / (b - a))
                    if (a - hi) * (b - hi) <= 0:
                        trans.append(x - 1 + (hi - a) / (b - a))
            trans = np.array(sorted(set(round(t, 2) for t in trans)))
            for side, (k, b0) in enumerate(lines):
                x = k * y + b0
                near = trans[np.abs(trans - x) <= 16] if len(trans) else trans
                if len(near) == 0:
                    break
                offs[side].append(float(near[np.argmin(np.abs(near - x))] - x))
        if len(offs[0]) == 8 and len(offs[1]) == 8:
            out.append((float(np.median(offs[0])), float(np.median(offs[1]))))
    return out[0] if len(out) == 1 else None


def g8_check(b, res, tag, out_dir, budget_px=1.0, stills=3):
    """One context: the layer is available, the depth state is VALID, and the cut edge sits on the
    block's silhouette (50 %-crossing sub-pixel edge vs the pillar's wood-boundary silhouette fit,
    medians over 8 scanlines, median over `stills` grabs)."""
    time.sleep(1.5)
    lw, n, _ = world_status(b)
    ls, rs_, shots = [], [], []
    for i in range(stills):
        png = ev.capture(b, out_dir / f"{tag}-{i}.png", hide_overlay=True)[0]
        shots.append(png)
        f = np.asarray(Image.open(png).convert("RGB")).astype(np.int16)
        o = subpx_offsets(f)
        if o:
            ls.append(o[0])
            rs_.append(o[1])
        time.sleep(0.35)
    res.captures += shots
    depth = lw.get("depth") or {}
    base_ok = lw.get("available") is True and n.get("sceneDepthState") == 1 and depth.get("w") == 1920
    if not ls:
        res.note(f"{tag}: world available {lw.get('available')} (reason '{lw.get('reason')}'), state "
                 f"{n.get('sceneDepthState')}, depth {depth.get('w')}x{depth.get('h')} — NOT MEASURABLE "
                 f"(no straddling box in the grabs)")
        return False
    lm, rm = float(np.median(ls)), float(np.median(rs_))
    worst = max(abs(lm), abs(rm))
    ok = base_ok and worst <= budget_px
    res.note(f"{tag}: world available {lw.get('available')} (reason '{lw.get('reason')}'), state "
             f"{n.get('sceneDepthState')}, depth {depth.get('w')}x{depth.get('h')} fmt {depth.get('format')}, "
             f"cut-edge medians over {stills} stills L {lm:+.2f} / R {rm:+.2f} px "
             f"(budget ≤ {budget_px} px; the detector's own residual is ~±0.5 px, the probe's calibrated "
             f"colour-vs-depth comparison measured 0.0-0.6 px) → {'OK' if ok else 'FAIL'}")
    return ok


def g8(b):
    res = Result("G8", "Is the scene depth read at Present this frame's finished main-view depth, in every context?")
    d = OUT / "G8"
    g7m = g7_module()
    rows = {}
    try:
        # editor: the probe's still camera.
        ensure_gallery(b, g7m)
        gn.editor_cam(b, 784, 24, 784, 0, 15, 70)
        world_scene(b, "t17-g8", [G8_BOX])
        wait_native(b, 40)
        rows["editor"] = g8_check(b, res, "editor", d)

        # test-drive: the car parked at the spawn; the world box ahead of it, half behind the wall.
        # The cut-edge metric needs the probe's static backdrop, which the chase camera does not frame;
        # here the layer's availability, depth state and the mark's occlusion (mask area far below the
        # overlay's) carry the check.
        g7m.drive(b)
        world_scene(b, "t17-g8", [
            {"id": "m", "kind": "sphere", "color": "#FF00FF",
             "anchor": {"car": "viewed", "offset": [0, 1.0, 6], "frame": "car"},
             "radiusM": 0.8, "outlinePx": 0}])
        time.sleep(3.0)
        lw, n, s = world_status(b)
        png = ev.capture(b, d / "test-drive.png", hide_overlay=True)[0]
        res.captures.append(png)
        im = rgb(png)
        full = int(((im[..., 0] > 180) & (im[..., 2] > 180) & (im[..., 1] < 90)).sum())
        rows["test-drive"] = lw.get("available") is True and n.get("sceneDepthState") == 1 and full >= 200
        res.note(f"test-drive: world available {lw.get('available')} (reason '{lw.get('reason')}'), state "
                 f"{n.get('sceneDepthState')}, depth {(lw.get('depth') or {}).get('w')}x{(lw.get('depth') or {}).get('h')}, "
                 f"car-anchored box drawn {full} px → {'OK' if rows['test-drive'] else 'FAIL'}")

        # solo play: PlayMap a School mode map (see SOLO_MAP), then try the paused frame there.
        if solo_map_allowed(SOLO_MAP):
            g8_solo_and_pause(b, res, rows, d)
        else:
            rows["solo"] = rows["pause"] = None
            res.note("solo + pause: NOT TESTED - no Openplanet School mode map configured "
                     "(DRAW3D_SOLO_SCHOOL_MAP); official campaign maps and their copies are never used")

        # back to the editor for the close-out still on the strict metric.
        b.call("ControlValidation", {"action": "requestLeavePlayground"})
        t0 = time.monotonic()
        while time.monotonic() - t0 < 60 and b.ok("GetMode", {}).get("mode", "") != "Menu":
            time.sleep(2.0)
        ensure_gallery(b, g7m)
        gn.editor_cam(b, 784, 24, 784, 0, 15, 70)
        world_scene(b, "t17-g8", [G8_BOX])
        time.sleep(2.0)
        rows["editor-strict"] = g8_check(b, res, "editor-strict", d)
    except Exception as e:  # noqa: BLE001 - a context that cannot be reached is recorded, not fatal
        res.note(f"context raised {e!r}; recorded as not tested")
    finally:
        try:
            close(b, "t17-g8")
        except Exception:  # noqa: BLE001
            pass
    return g8_finish(res, rows)


def g8_solo_and_pause(b, res, rows, d):
    """Solo play on SOLO_MAP (an Openplanet School mode map only), then the pause frame there."""
    if not solo_map_allowed(SOLO_MAP):  # never an official map (Max's rule)
        raise AssertionError(f"refusing SOLO_MAP {SOLO_MAP!r}: only Openplanet School mode maps (School_*) are used")
    r = b.call("BackToMainMenu", {})
    if not r.get("success") and "DIALOG" in json.dumps(r):
        b.call("SaveMapFlow", {"save": False})
        b.call("BackToMainMenu", {})
    t0 = time.monotonic()
    while time.monotonic() - t0 < 60 and b.ok("GetMode", {}).get("mode", "") != "Menu":
        time.sleep(2.0)
    pm = b.call("PlayMap", {"path": SOLO_MAP, "waitMs": 30000})
    if not pm.get("success"):
        raise AssertionError(f"PlayMap {SOLO_MAP} failed: {pm!r}")
    mode = ""
    t0 = time.monotonic()
    while time.monotonic() - t0 < 90:  # unwind → menu → load → Race; ignore everything else
        mode = b.ok("GetMode", {}).get("mode", "")
        if mode == "Race":
            break
        time.sleep(2.0)
    if mode != "Race":
        raise AssertionError(f"PlayMap never reached Race (last mode {mode!r})")
    world_scene(b, "t17-g8", [  # frame car: 6 m ahead whatever way the map's spawn faces
        {"id": "m", "kind": "sphere", "color": "#FF00FF",
         "anchor": {"car": "viewed", "offset": [0, 1.0, 6], "frame": "car"},
         "radiusM": 0.8, "outlinePx": 0}])
    time.sleep(4.0)
    lw3, n3, _ = world_status(b)
    png = ev.capture(b, d / "solo.png", hide_overlay=True)[0]
    res.captures.append(png)
    rows["solo"] = lw3.get("available") is True and n3.get("sceneDepthState") == 1
    res.note(f"solo ({mode}): world available {lw3.get('available')} (reason '{lw3.get('reason')}'), state "
             f"{n3.get('sceneDepthState')}, depth {(lw3.get('depth') or {}).get('w')}x{(lw3.get('depth') or {}).get('h')} "
             f"→ {'OK' if rows['solo'] else 'FAIL'}")

    # pause: ControlPause's programmatic in-game menu is the only pause the API has; it did not
    # freeze the clocks (paused False — the tool's own UNPROVEN-live item). Record the freeze as
    # not achievable, and what IS observable: the layer staying live with the menu up.
    p = b.call("ControlPause", {"action": "pause", "holdMs": 400})
    paused = bool((p.get("output") or {}).get("paused"))
    b.call("ControlPause", {"action": "resume"})
    time.sleep(1.0)
    lw2, n2, _ = world_status(b)
    png = ev.capture(b, d / "pause.png", hide_overlay=True)[0]
    res.captures.append(png)
    res.note(f"pause: paused {paused} (ControlPause's programmatic menu does not freeze the clocks "
             f"in this build — the tool's UNPROVEN-live item, observed false); with the menu up the "
             f"layer stayed available {lw2.get('available')}, state {n2.get('sceneDepthState')}")
    rows["pause"] = None  # frozen-frame context unreachable without OS input; not claimed


def g8_finish(res, rows):
    rows["replay"] = None
    res.note("replay: NOT TESTED — the lease exposes no replay loader (tm-control-mcp has no replay tool)")
    rows["render-scale-50"] = rows["render-scale-200"] = rows["aa-on"] = None
    res.note("render scale 50 %/200 % and AA on: NOT TESTED — the lease exposes no programmatic path to "
             "the game's render-scale/AA settings (tm-control-mcp's display tool covers bloom only; the "
             "video settings live in the profile Gbx). The strict metric is measured at 100 %.")
    # contexts recorded as None (pause/replay/render-scale) are explicitly not-tested with a reason,
    # which the brief allows; PASS requires every context that COULD be tested to pass.
    # solo is None (not tested, with a reason) when no School mode map is configured.
    ok = bool(rows.get("editor")) and bool(rows.get("editor-strict")) and rows.get("test-drive") and \
        rows.get("solo") is not False
    res.verdict = "PASS" if ok else ("PARTIAL" if any(rows.values()) else "FAIL")
    res.claim = "Observed"
    res.stats = {"contexts": {k: (False if v is None else bool(v)) for k, v in rows.items()},
                 "notTested": [k for k, v in rows.items() if v is None]}
    res.previews = [ev.preview(c, PREVIEW / "G8" / (Path(c).stem + ".jpg")) for c in res.captures[:2:]]
    return res


def g9(b):
    res = Result("G9", "Is world occlusion frame-aligned under motion?")
    d = OUT / "G9"

    def summary(v):
        return {"n": len(v), "medianPx": round(float(np.median(v)), 2),
                "p95Px": round(float(np.percentile(v, 95)), 2), "maxPx": round(float(np.max(v)), 2)} if v else {"n": 0}

    # (a) still: 12 grabs through boundary_offsets.
    ensure_gallery(b, g7_module())
    gn.editor_cam(b, 784, 24, 784, 0, 15, 70)
    world_scene(b, "t17-g9", [G8_BOX])
    wait_native(b, 40)
    still = []
    for i in range(12):
        time.sleep(0.35)
        png = ev.capture(b, d / f"still-{i:02d}.png", hide_overlay=True)[0]
        res.captures.append(png)
        f = np.asarray(Image.open(png).convert("RGB")).astype(np.int16)
        o = gh.boundary_offsets(f)
        if o:
            still.append(max(abs(o[0]), abs(o[1])))
        res.note(f"still {i:02d}: offsets {o}")
    stat = {"still": summary(still)}
    still_ok = bool(still) and max(still) <= 1.0
    res.note(f"(a) still: {summary(still)} (budget ≤ 1 px max) → {'OK' if still_ok else 'FAIL'}")

    # (b) orbit 90 deg/s, (c) pan 60 deg/s: 600-frame lossless clips through the probe's G9 metric.
    def orbit(stop, t0):
        # A sine swing about the box-facing heading; peak rate 40 deg * 2pi / 2.8 s = 90 deg/s (G9's rate).
        # A continuous 90 deg/s spin sweeps the fixture out of the measured band for whole revolutions,
        # so the swing holds it in frame while matching the spec's angular rate at its peak.
        log = []
        while not stop.is_set():
            t = time.monotonic() - t0
            gn.editor_cam_fast(b, 784, 24, 784, 40.0 * math.sin(t * 2 * math.pi / 2.8), 15, 70)
            log.append([round(t, 3)])
            time.sleep(1 / 60)
        return log

    def pan(stop, t0):
        log = []
        while not stop.is_set():
            t = time.monotonic() - t0
            x = 784 + 12 * math.sin(t * 2 * math.pi / 4.0)  # peak rate ~ 2*pi*12/4 ≈ 19 m/s; the pillar sweeps fast
            gn.editor_cam_fast(b, x, 24, 784, 0, 15, 70)
            log.append([round(t, 3)])
            time.sleep(1 / 60)
        return log

    clips = {}
    for name, drive, seconds in (("orbit-90", orbit, 10), ("pan-60", pan, 10)):
        gn.scene(b, "t17-g9", [G8_BOX], layer="world")
        gn.clip(b, name, f"G9 {name}: world occlusion under motion",
                "A world box straddling the pillar; the camera driven per G9; lossless capture.",
                "The cut edge stays on the block's silhouette in every frame.", seconds,
                drive=drive, lossless=True,
                analyse=lambda p, log: gh.edge_analysis(p, log, 0.3, seconds - 0.3))
        side_p = ev.EVIDENCE / "gallery-native" / f"{name}.json"
        side = json.loads(side_p.read_text()) if side_p.exists() else {}
        side = (side.get("measurements") or {}) if "measurements" in side else side
        clips[name] = side
    stat["orbit-90"] = clips.get("orbit-90", {}).get("moving") or clips.get("orbit-90", {}).get("still")
    stat["pan-60"] = clips.get("pan-60", {}).get("moving") or clips.get("pan-60", {}).get("still")
    for name in ("orbit-90", "pan-60"):
        m = clips.get(name, {})
        g = m.get("g9Motion")
        res.note(f"({name}): moving {m.get('moving')}, still {m.get('still')}, slope {m.get('offsetVsShiftSlope')} "
                 f"(stale depth: slope ~1), world shifts up to {m.get('worldShiftMaxPx')} px/frame → "
                 f"{'OK' if g == 'pass' else 'FAIL'}")

    # (d) car: the probe's car-anchor case on the shipped DLL, recorded as a lossless clip.
    g7m = g7_module()
    g7m.leave_drive(b)
    world_scene(b, "t17-g9", [
        {"id": "halo", "kind": "ring", "radiusM": 2.6, "color": "#00FF00", "widthPx": 5,
         "anchor": {"car": "viewed"}}])
    g7m.drive(b)
    time.sleep(2.0)

    def gas(stop, t0):
        b.call("CarControl.SetInput", {"gas": 1, "steer": 0, "brake": 0, "active": True})
        stop.wait(8)
        b.call("CarControl.SetInput", {"active": False})
        return [[round(time.monotonic() - t0, 3), "gas"]]
    gn.clip(b, "car", "G9 (d): world ring behind the car under full throttle",
            "Test drive; a world ring anchored to the viewed car; the car body occludes its far half.",
            "The hidden arc follows the car's silhouette with no lag.", 9, drive=gas, lossless=True)
    g7m.leave_drive(b)
    close(b, "t17-g9")
    motion_ok = all((clips.get(k, {}).get("g9Motion") == "pass") for k in ("orbit-90", "pan-60"))
    res.verdict = "PASS" if (still_ok and motion_ok) else "FAIL"
    res.claim = "Observed"
    res.stats = stat
    res.previews = [ev.preview(c, PREVIEW / "G9" / (Path(c).stem + ".jpg")) for c in res.captures[:4:4]]
    return res


def g10(b):
    g7m = g7_module()
    res = Result("G10", "Does the world layer coexist and survive the lifecycle?")
    SELF = "tm-mcp-pack-3d"
    ok_all = True
    try:
        ensure_gallery(b, g7m)
        world_scene(b, "t17-g10", [G8_BOX])
        scene(b, "t17-g10-o", [{"id": "o", "kind": "box", "min": [770, 32, 780], "max": [800, 40, 800],
                                "color": "#00FFFF"}])
        wait_native(b, 40)
        res.note("baseline: world + overlay scenes live, native bound")

        def republish():
            # after a reload the plugin's scenes are gone, and the R76 idle short-circuit means the
            # renderer binds only once a scene publishes — republish before waiting on native.
            world_scene(b, "t17-g10", [G8_BOX])
            scene(b, "t17-g10-o", [{"id": "o", "kind": "box", "min": [770, 32, 780], "max": [800, 40, 800],
                                    "color": "#00FFFF"}])

        def step(tag, action):
            nonlocal ok_all
            action()
            time.sleep(4.0)
            republish()
            wait_native(b, 60)
            lw, n, _ = world_status(b)
            alive = g7m.game_alive()
            ok = alive and lw.get("available") is True and n.get("wrongThreadCalls") == 0
            ok_all = ok_all and ok
            res.note(f"{tag}: alive {alive}, world available {lw.get('available')} (reason '{lw.get('reason')}'), "
                     f"wrongThreadCalls {n.get('wrongThreadCalls')}, worldSkipped {n.get('worldSkipped')} → "
                     f"{'OK' if ok else 'FAIL'}")

        step("reload", lambda: g7m.plugin(b, "reload", SELF))
        # disable: the plugin is off, so its tools are gone — the honest check is that the game survives
        # and the tools return on enable.
        b.call("ControlPlugin", {"action": "disable", "id": SELF})
        time.sleep(6.0)
        alive_disabled = g7m.game_alive()
        b.call("ControlPlugin", {"action": "enable", "id": SELF})
        time.sleep(8.0)
        step("re-enabled", lambda: None)
        res.note(f"disable: game alive while the plugin was off {alive_disabled}, tools back on enable → "
                 f"{'OK' if alive_disabled else 'FAIL'}")
        ok_all = ok_all and alive_disabled
    except Exception as e:  # noqa: BLE001
        res.note(f"lifecycle raised {e!r}")
        ok_all = False
    # 5-minute soak in play with the world scene live.
    try:
        g7m.drive(b)
        world_scene(b, "t17-g10", [
            {"id": "m", "kind": "sphere", "color": "#FF00FF",
             "anchor": {"car": "viewed", "offset": [0, 1.0, 6], "frame": "car"},
             "radiusM": 0.8, "outlinePx": 0}])
        n0 = world_status(b)[1]
        skipped0 = n0.get("worldSkipped", 0)
        drawn0 = n0.get("framesDrawn", 0)
        t0 = time.monotonic()
        worst_gap = 0.0
        while time.monotonic() - t0 < 300:
            time.sleep(25)
            s = ev.status(b)
            if not g7m.game_alive():
                res.note("soak: GAME GONE")
                ok_all = False
                break
            lw, n, _ = world_status(b)
            worst_gap = max(worst_gap, s["native"].get("missedOpportunities", 0) - n0.get("missedOpportunities", 0))
            res.note(f"soak {time.monotonic() - t0:.0f} s: world available {lw.get('available')}, "
                     f"worldSkipped {n.get('worldSkipped')} (base {skipped0}), framesDrawn "
                     f"{n.get('framesDrawn', 0) - drawn0}+")
        lw, n, _ = world_status(b)
        soak_ok = n.get("worldSkipped", 0) == skipped0 and n.get("framesDrawn", 0) > drawn0 + 1000
        ok_all = ok_all and soak_ok
        res.note(f"soak done: worldSkipped {n.get('worldSkipped')} (must stay {skipped0}), frames drawn "
                 f"+{n.get('framesDrawn', 0) - drawn0} → {'OK' if soak_ok else 'FAIL'}")
        g7m.leave_drive(b)
    except Exception as e:  # noqa: BLE001
        res.note(f"soak raised {e!r}")
        ok_all = False
    finally:
        try:
            close(b, "t17-g10")
            close(b, "t17-g10-o")
        except Exception:  # noqa: BLE001
            pass
    res.note("window resize / render-scale change: NOT TESTED — the lease display is fixed-size and the "
             "game's render-scale setting has no programmatic path (bloom-only display tool)")
    res.verdict = "PASS" if ok_all else "FAIL"
    res.claim = "Observed"
    return res


GATES = {"G0": g0, "G1": g1, "G2": g2, "G3": g3, "G4": g4, "G5": g5, "G6": g6, "G8": g8, "G9": g9, "G10": g10}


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
