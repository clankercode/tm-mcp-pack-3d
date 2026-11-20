"""Acceptance matrix A1-A17 (spec 08 § Acceptance matrix (v1)), live on a lease.

Each test asserts the spec's Expected column and saves its evidence: window grabs (settled, see gates.settled)
under docs/evidence/raw/A<n>/ (not committed), a JPEG preview under docs/evidence/A<n>/, and a result record
docs/evidence/A<n>/result.json. Rows covered by an existing runner delegate to it and record its outcome.
Rows that cannot run on this lease skip with the reason (spec 08: "not tested" is a result, not a pass).

Run (lease only):  TM_MCP_PORT=<port> OPENPLANET_DIR=<lease OpenplanetNext> pytest tests/live/test_acceptance.py
"""
import copy
import json
import math
import subprocess
import sys
import time
from pathlib import Path

import numpy as np
import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import evidence as ev  # noqa: E402
import gates as G  # noqa: E402

RAW = ev.RAW
EVID = ev.EVIDENCE
TX, TY, TZ = G.TARGET

# The brief's canonical example, placed around the blank editor's orbit target.
CANONICAL = [
    {"id": "zone", "kind": "box", "min": [TX - 20, TY + 1, TZ - 20], "max": [TX + 20, TY + 17, TZ + 20], "color": "info"},
    {"id": "route", "kind": "path", "points": [[TX - 48, TY + 2, TZ - 28], [TX - 18, TY + 4, TZ + 12], [TX + 22, TY + 10, TZ + 22],
                                                [TX + 52, TY + 2, TZ + 42]],
     "smooth": "catmull", "stroke": {"style": "screen", "widthPx": 5}, "endCap": "arrow"},
    {"id": "ball", "kind": "sphere", "radiusM": 1.5, "follow": {"path": "route", "durationSec": 4, "loop": "loop"}},
    {"id": "note", "kind": "callout", "anchor": {"object": "ball"}, "text": "Shortcut: 1.2 s faster",
     "target": {"screen": [0.72, 0.18]}},
]


def record(row, **fields):
    d = EVID / row
    d.mkdir(parents=True, exist_ok=True)
    fields["row"] = row
    fields["at"] = time.strftime("%Y-%m-%d %H:%M:%S")
    (d / "result.json").write_text(json.dumps(fields, indent=1, default=str) + "\n")


def grab(b, row, name, expect_mark=None, preview=True):
    p = G.settled(b, RAW / row / f"{name}.png", expect_mark=expect_mark)
    if preview:
        ev.preview(p, EVID / row / f"{name}.jpg")
    return p


def create(b, scene, objects, **kw):
    req = {"scene": scene, "scope": "session", "ttlSec": 900, "objects": copy.deepcopy(objects), "replace": True}
    req.update(kw)
    r = b.call("Draw3D.CreateScene", req)
    assert r.get("success"), r
    return r["output"]


def inspect(b, scene):
    return b.ok("Draw3D.Inspect", {"scene": scene})


def objs_by_id(ins):
    return {o["id"]: o for o in ins["objects"]}


@pytest.fixture(scope="module")
def editor(bridge):
    """A blank stadium map in the editor, camera on the orbit target."""
    mode = bridge.ok("GetMode", {})["mode"]
    if mode != "MapEditor":
        if mode == "MapEditor_Test":
            bridge.call("ControlValidation", {"action": "requestLeavePlayground"})
        else:
            r = bridge.call("EditNewMap", {"vista": "stadium155-day"})
            if not r.get("success") and "DIALOG" in json.dumps(r):
                bridge.call("SaveMapFlow", {"save": False})
                bridge.call("EditNewMap", {"vista": "stadium155-day"})
        t0 = time.monotonic()
        while time.monotonic() - t0 < 120 and bridge.ok("GetMode", {})["mode"] != "MapEditor":
            time.sleep(2)
    G.static_view(bridge)
    return bridge


def ensure_native(b):
    s = ev.status(b)
    assert s["renderer"]["mode"] == "native", f"acceptance runs in native mode (eligibility); got {s['renderer']}"


# ---- A1 ---------------------------------------------------------------------------------------------------------

def test_a1_canonical_in_editor(editor, run_token):
    b, scene = editor, f"{run_token}-a1"
    try:
        create(b, scene, CANONICAL, fade=0)
        G.wait_native(b)
        b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "manual", "timeSec": 1.6})
        shot = grab(b, "A1", "canonical", expect_mark=None)
        ins = inspect(b, scene)
        o = objs_by_id(ins)
        im = G.rgb(shot)
        # The route stroke (info/accent palette) and the box are drawn; the callout is shown and the ball is on screen.
        assert o["zone"]["state"] in ("onscreen", "partial"), o["zone"]
        assert o["route"]["state"] in ("onscreen", "partial"), o["route"]
        assert o["ball"]["state"] == "onscreen", o["ball"]
        assert o["note"]["callout"] == "shown", o["note"]
        # Moving ball: two manual times give two different screen positions.
        c1 = o["ball"]["screenBox"]
        b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "manual", "timeSec": 2.6})
        c2 = objs_by_id(inspect(b, scene))["ball"]["screenBox"]
        moved = math.hypot((c1[0] + c1[2]) / 2 - (c2[0] + c2[2]) / 2, (c1[1] + c1[3]) / 2 - (c2[1] + c2[3]) / 2)
        assert moved > 0.01, (c1, c2)
        # Arrowhead: the path's end cap is part of its packet strokes; the native stats show strokes drawn.
        n = ev.status(b)["native"]
        assert n["strokeSegs"] > 0 and n["solidVerts"] > 0 and n["translucentVerts"] > 0, n
        record("A1", result="PASS", inspect=ins, native=n, moved=moved, capture=str(shot.relative_to(ev.ROOT)),
               imageMean=float(im.mean()))
    finally:
        b.call("Draw3D.CloseScene", {"scene": scene})


# ---- A2 ---------------------------------------------------------------------------------------------------------

def test_a2_canonical_in_test_drive(editor, run_token):
    """Test-drive half of A2 (solo play needs a published map and a race: recorded separately as not tested)."""
    b, scene = editor, f"{run_token}-a2"
    r = b.call("EditNewMap", {"vista": "stadium155-day"})
    if not r.get("success") and "DIALOG" in json.dumps(r):
        b.call("SaveMapFlow", {"save": False})
        b.call("EditNewMap", {"vista": "stadium155-day"})
    t0 = time.monotonic()
    while time.monotonic() - t0 < 120 and b.ok("GetMode", {})["mode"] != "MapEditor":
        time.sleep(2)
    time.sleep(2)
    try:
        create(b, scene, CANONICAL, fade=0)
        r = b.call("ControlValidation", {"action": "testFromCoord", "x": 24, "y": 9, "z": 22, "dir": "North", "waitMs": 20000})
        assert (r.get("output") or {}).get("playgroundStarted"), r
        time.sleep(3)
        s = ev.status(b)
        assert s["camera"]["context"] == "playground", s["camera"]
        shot = grab(b, "A2", "test-drive")
        o = objs_by_id(inspect(b, scene))
        visible = [k for k, v in o.items() if v.get("state") in ("onscreen", "partial")]
        assert s["renderer"]["mode"] == "native"
        assert visible, o
        record("A2", result="PARTIAL", testDrive="PASS", soloPlay="not tested: needs a validated, saved map played "
               "from the menu; the lease's editor maps have no start/finish", visible=visible,
               capture=str(shot.relative_to(ev.ROOT)))
    finally:
        b.call("Draw3D.CloseScene", {"scene": scene})
        b.call("ControlValidation", {"action": "requestLeavePlayground"})
        t0 = time.monotonic()
        while time.monotonic() - t0 < 120 and b.ok("GetMode", {})["mode"] != "MapEditor":
            time.sleep(2)
        G.static_view(b)


# ---- A3 ---------------------------------------------------------------------------------------------------------

def test_a3_route_through_near_plane(editor, run_token):
    """Fly the camera along a route that passes through it: no mirrored/stretched geometry; the callout hides."""
    b, scene = editor, f"{run_token}-a3"
    route = [[TX - 60, TY + 6, TZ], [TX, TY + 6, TZ], [TX + 60, TY + 6, TZ]]
    try:
        create(b, scene, [
            {"id": "r", "kind": "path", "points": route, "stroke": {"style": "tube", "diameterM": 1.0}, "color": "#FF00FF"},
            {"id": "c", "kind": "callout", "anchor": {"object": "r", "at": "center"}, "text": "A3"}], fade=0)
        G.wait_native(b)
        rows, shots = [], []
        # Camera on the route's line, looking along it, moving from before its start, through it, to past the end.
        for i, x in enumerate(range(-80, 81, 20)):
            b.ok("SetEditorCamera", {"x": TX + x, "y": TY + 6, "z": TZ, "hAngle": 90, "vAngle": 0, "distance": 0.5})
            p = grab(b, "A3", f"fly-{i:02d}", preview=(i % 4 == 0))
            im = G.rgb(p)
            # Pure #FF00FF only: shading keeps green <= 4 on drawn tube pixels (p95), while dim purple scenery that
            # the loose G.magenta test also catches sits at green 39-68 (l5, 2026-11-20).
            m = G.magenta(im) & (im[..., 1] < 30)
            # Drawn geometry is clumps; a lone pixel on an editor UI panel's anti-aliased edge also passes the
            # colour test (l5 2026-11-20: one px at a white|blue panel edge, in one of the two settled grabs).
            pad = np.pad(m, 1).astype(np.uint8)
            near = sum(pad[1 + dy:pad.shape[0] - 1 + dy, 1 + dx:pad.shape[1] - 1 + dx] for dy in (-1, 0, 1) for dx in (-1, 0, 1))
            clumped = m & (near >= 3)
            ys, xs = np.nonzero(clumped)  # the span of drawn geometry, not of stray UI-edge pixels
            o = objs_by_id(inspect(b, scene))
            # Stretched/mirrored geometry shows as magenta spanning (nearly) the whole frame width at a single row band,
            # or magenta when the whole route is behind the camera.
            span = int(xs.max() - xs.min()) if len(xs) else 0
            rows.append({"x": x, "magentaPx": int(m.sum()), "clumpedPx": int(clumped.sum()), "span": span,
                         "route": o["r"]["state"], "callout": o["c"]["callout"]})
            shots.append(p)
        record("A3", rows=rows)
        for r in rows:
            if r["route"] == "behind":
                assert r["clumpedPx"] == 0, r  # nothing drawn from geometry behind the camera
        inside = [r for r in rows if -60 < r["x"] < 60]
        # Stretched/mirrored geometry is a band across (nearly) the whole width; the tube seen end-on stays local
        # (max 242 px of 1920 on l5, 2026-11-20).
        width = G.rgb(shots[0]).shape[1]
        assert all(r["span"] < 0.5 * width for r in rows), rows
        assert all(r["callout"] != "shown" or r["route"] != "behind" for r in rows)
        # The callout's anchor (route centre) is behind the camera once we have passed it: it hides.
        assert any(r["callout"].startswith("hidden") for r in rows if r["x"] > 0), rows
        record("A3", result="PASS", rows=rows, inside=inside)
    finally:
        b.call("Draw3D.CloseScene", {"scene": scene})
        G.static_view(b)


# ---- A4 ---------------------------------------------------------------------------------------------------------

def test_a4_camera_inside_translucent_box(editor, run_token):
    b, scene = editor, f"{run_token}-a4"
    try:
        create(b, scene, [{"id": "room", "kind": "box", "min": [TX - 10, TY, TZ - 10], "max": [TX + 10, TY + 10, TZ + 10],
                           "color": "#FF00FF", "fill": {"opacity": 0.35}}], fade=0)
        b.ok("SetEditorCamera", {"x": TX, "y": TY + 5, "z": TZ, "hAngle": 30, "vAngle": 5, "distance": 0.5})
        G.wait_native(b)
        counts = []
        for i in range(6):
            p = grab(b, "A4", f"inside-{i}", preview=(i == 0))
            # The 3D view only (rows 100:700, cols 300:1700 at 1920x1080, scaled to the grab): the editor's toolbars,
            # palettes and tooltips change state on their own (a block palette popped up in one grab on l5,
            # 2026-11-20), which is not flicker of the box.
            im = crop(G.rgb(p), (100 / 1080, 700 / 1080), (300 / 1920, 1700 / 1920))
            r, g, bl = im[..., 0], im[..., 1], im[..., 2]
            tint = (r - g > 25) & (bl - g > 25)  # translucent magenta over the scene
            counts.append(float(tint.mean()))
        o = objs_by_id(inspect(b, scene))
        spread = max(counts) - min(counts)
        record("A4", result="PASS" if min(counts) > 0.5 and spread < 0.02 else "FAIL", tintedFraction=counts,
               spread=spread, state=o["room"]["state"])
        assert min(counts) > 0.5, counts   # inner walls visible: the whole view is tinted
        assert spread < 0.02, counts       # no flicker across grabs
    finally:
        b.call("Draw3D.CloseScene", {"scene": scene})
        G.static_view(b)


# ---- A5 ---------------------------------------------------------------------------------------------------------

def test_a5_twenty_overlapping_boxes_orbit(editor, run_token):
    b, scene = editor, f"{run_token}-a5"
    colors = ["#FF0000", "#00FF00", "#0000FF", "#FFFF00", "#00FFFF"]
    boxes = [{"id": f"b{i}", "kind": "box", "center": [TX + (i % 5) * 3 - 6, TY + 4, TZ + (i // 5) * 3 - 4.5],
              "size": [6, 6, 6], "color": colors[i % 5], "fill": {"opacity": 0.3}} for i in range(20)]
    try:
        create(b, scene, boxes, fade=0)
        G.wait_native(b)
        frames = []
        for i, h in enumerate(range(0, 360, 15)):
            G.camera(b, h, v=25, dist=45)
            time.sleep(0.4)
            p = grab(b, "A5", f"orbit-{i:02d}", preview=(i % 6 == 0))
            frames.append(G.rgb(p).astype(np.int16))
        # Popping: consecutive 15° steps should change smoothly. Compare the mean change between consecutive
        # frames; a sort pop shows as a single step far above the median step.
        steps = [float(np.abs(frames[i + 1] - frames[i]).mean()) for i in range(len(frames) - 1)]
        med = float(np.median(steps))
        worst = max(steps)
        record("A5", result="PASS" if worst < 3 * med else "FAIL", steps=steps, median=med, worst=worst,
               note="expected swaps (spec R10) change by a similar amount to the orbit step; a pop is a > 3× outlier")
        assert worst < 3 * med, steps
    finally:
        b.call("Draw3D.CloseScene", {"scene": scene})
        G.static_view(b)


# ---- A6 ---------------------------------------------------------------------------------------------------------

def test_a6_thin_translucent_path_joints(editor, run_token):
    b, scene = editor, f"{run_token}-a6"
    zig = [[TX - 20 + 4 * i, TY + 2, TZ + (6 if i % 2 else -6)] for i in range(11)]
    try:
        create(b, scene, [{"id": "z", "kind": "path", "points": zig, "stroke": {"style": "screen", "widthPx": 10},
                           "color": "#FF00FF", "opacity": 0.5}], fade=0)
        b.ok("SetEditorCamera", {"x": TX, "y": TY, "z": TZ, "hAngle": 0, "vAngle": 89, "distance": 60})
        G.wait_native(b)
        p = grab(b, "A6", "zigzag")
        im = G.rgb(p)
        r, g, bl = im[..., 0], im[..., 1], im[..., 2]
        stroke = (r - g > 40) & (bl - g > 40)
        vals = (r[stroke] - g[stroke]).astype(float)
        # Single coverage: the stroke's tint strength is uniform; a darker (double-blended) joint is a cluster of
        # pixels well above the body's tint.
        body = float(np.median(vals))
        over = float((vals > body * 1.25).mean())
        record("A6", result="PASS" if over < 0.01 else "FAIL", strokePx=int(stroke.sum()), medianTint=body,
               fractionAbove125pct=over)
        assert stroke.sum() > 2000
        assert over < 0.01, (body, over)
    finally:
        b.call("Draw3D.CloseScene", {"scene": scene})
        G.static_view(b)


# ---- A7 ---------------------------------------------------------------------------------------------------------

def test_a7_render_scale_and_window_modes():
    pytest.skip("not tested: render scale, window resize and fullscreen↔windowed change the leased game's video "
                "settings/window (the owner's lease configuration); needs an owner-approved run")


# ---- A8 ---------------------------------------------------------------------------------------------------------

def test_a8_vector_fallback(editor, run_token):
    b, scene = editor, f"{run_token}-a8"
    try:
        create(b, scene, CANONICAL, fade=0)
        G.wait_native(b)
        b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "manual", "timeSec": 1.6})
        native = grab(b, "A8", "native")
        b.ok("SetPluginSetting", {"id": "tm-mcp-pack-3d", "varName": "Renderer", "value": 2, "save": False})
        ev.wait_status(b, lambda s: s["renderer"]["mode"] == "vector", 20, "vector")
        s = ev.status(b)
        # Grabs lag the renderer switch (gates.settled); wait until the 3D band differs from the native grab.
        vector = until_band_changes(b, RAW / "A8" / "vector.png", native)
        ev.preview(vector, EVID / "A8" / "vector.jpg")
        b.call("Draw3D.CloseScene", {"scene": scene})
        bare = until_band_changes(b, RAW / "A8" / "no-marks.png", vector)
        A, V, Z = (band(G.rgb(p)) for p in (native, vector, bare))
        # The marks' footprint: native pixels that differ from the scene-free grab. Vector must draw on most of the
        # same footprint (recognisable) while the two renders are not the same frame (a stale grab is identical).
        marks = np.abs(A - Z).max(axis=2) > 40
        vec_marks = np.abs(V - Z).max(axis=2) > 40
        overlap = float((marks & vec_marks).sum() / max(1, marks.sum()))
        diff = float((np.abs(A - V).max(axis=2) > 40).mean())
        ok = s["renderer"]["mode"] == "vector" and s["renderer"].get("reason") == "disabled_by_setting" \
            and marks.sum() > 2000 and 0 < diff < 0.05 and overlap > 0.5
        record("A8", result="PASS" if ok else "FAIL", renderer=s["renderer"], differingFraction=diff,
               markPx=int(marks.sum()), vectorOverlap=overlap,
               md5={"native": ev.pixel_md5(native), "vector": ev.pixel_md5(vector), "noMarks": ev.pixel_md5(bare)})
        assert s["renderer"]["mode"] == "vector" and s["renderer"].get("reason") == "disabled_by_setting", s["renderer"]
        assert marks.sum() > 2000, int(marks.sum())
        assert 0 < diff < 0.05, diff          # different frames (not a stale repeat), same picture
        assert overlap > 0.5, overlap         # vector draws over most of the native footprint
    finally:
        b.ok("SetPluginSetting", {"id": "tm-mcp-pack-3d", "varName": "Renderer", "value": 0, "save": False})
        b.call("Draw3D.CloseScene", {"scene": scene})


# ---- A9 / A10 / A11: delegate to the existing runners -----------------------------------------------------------

def run_pytest(row, *paths):
    log = RAW / row / "pytest.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    r = subprocess.run([sys.executable, "-B", "-m", "pytest", "-q", "-p", "no:cacheprovider", "-rs", *paths],
                       capture_output=True, text=True, cwd=ev.ROOT)
    log.write_text(r.stdout + r.stderr)
    summary = [l for l in r.stdout.splitlines() if " passed" in l or " failed" in l or " error" in l][-1:]
    return r.returncode, summary[0] if summary else r.stdout[-300:]


def test_a9_validation_corpus(bridge):
    rc, summary = run_pytest("A9", "tests/live/test_validation.py")
    record("A9", result="PASS" if rc == 0 else "FAIL", runner="tests/live/test_validation.py", summary=summary)
    assert rc == 0, summary


def test_a10_lifecycle_rows(bridge):
    rc, summary = run_pytest("A10", "tests/live/test_lifecycle.py")
    record("A10", result="PASS" if rc == 0 else "FAIL", runner="tests/live/test_lifecycle.py", summary=summary,
           note="callback-skipped unload row: not tested live (ControlPlugin has no kill path); covered by native lifecheck")
    assert rc == 0, summary


def test_a11_parity_corpus(bridge):
    rc, summary = run_pytest("A11", "tests/live/test_parity.py")
    record("A11", result="PASS" if rc == 0 else "FAIL", runner="tests/live/test_parity.py", summary=summary)
    assert rc == 0, summary


# ---- A12 --------------------------------------------------------------------------------------------------------

def test_a12_three_lighting_settings(bridge, run_token):
    b = bridge
    rows = []
    try:
        for vista in ("stadium155-day", "stadium155-night", "nostadium-day"):
            r = b.call("EditNewMap", {"vista": vista})
            if not r.get("success") and "DIALOG" in json.dumps(r):
                b.call("SaveMapFlow", {"save": False})
                r = b.call("EditNewMap", {"vista": vista})
            assert r.get("success"), r
            t0 = time.monotonic()
            while time.monotonic() - t0 < 120 and b.ok("GetMode", {})["mode"] != "MapEditor":
                time.sleep(2)
            time.sleep(3)
            G.static_view(b)
            scene = f"{run_token}-a12"
            create(b, scene, CANONICAL, fade=0)
            G.wait_native(b, 40)
            b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "manual", "timeSec": 1.6})
            p = grab(b, "A12", vista)
            rows.append({"vista": vista, "capture": str(p.relative_to(ev.ROOT))})
            b.call("Draw3D.CloseScene", {"scene": scene})
    finally:
        b.call("EditNewMap", {"vista": "stadium155-day"})
        t0 = time.monotonic()
        while time.monotonic() - t0 < 120 and b.ok("GetMode", {})["mode"] != "MapEditor":
            time.sleep(2)
        G.static_view(b)
    # Legibility is a reviewed judgement (spec 08: "capture set reviewed"); the palette's contrast checks are the
    # host test tests/test_palette.py. This row records the captures for that review.
    record("A12", result="CAPTURED (review pending)", rows=rows,
           note="snow is not an editor vista in TM2020; 'nostadium-day' stands in for the third lighting")


# ---- A13 --------------------------------------------------------------------------------------------------------

def test_a13_frame_freshness(editor, run_token):
    b = editor
    geo = [{"id": "s", "kind": "sphere", "center": [TX, TY + 4, TZ], "radiusM": 6, "color": "#FF00FF", "outlinePx": 0}]
    out = {}
    # (a) fade 0: CloseScene → the next packet is empty and the next frame shows no marks.
    scene = f"{run_token}-a13a"
    create(b, scene, geo, fade=0)
    G.wait_native(b)
    G.settled(b, RAW / "A13" / "a-before.png", expect_mark=True)
    n0 = ev.status(b)["native"]
    b.ok("Draw3D.CloseScene", {"scene": scene})
    time.sleep(0.5)
    n1 = ev.status(b)["native"]
    after = G.settled(b, RAW / "A13" / "a-after.png", expect_mark=False)
    out["a"] = {"lastPacketBytes": n1["lastPacketBytes"], "framesDrawnDelta": n1["framesDrawn"] - n0["framesDrawn"],
                "magentaAfter": int(G.magenta(G.rgb(after)).sum())}
    assert n1["lastPacketBytes"] == 160, n1  # header-only packet: the empty packet
    # (b) default fade (0.2 s): the name is reusable at once; marks still drawn early in the fade, gone after,
    # then exactly one empty packet. Window grabs lag ~3 s, so "early in the fade" is observed on the packet
    # stream (geometry packets drawn after CloseScene, before the empty one), not on pixels.
    scene = f"{run_token}-a13b"
    create(b, scene, geo)
    time.sleep(1.5)
    n0 = ev.status(b)["native"]
    b.ok("Draw3D.CloseScene", {"scene": scene})
    reuse = b.call("Draw3D.CreateScene", {"scene": scene, "scope": "session", "ttlSec": 60, "objects": [], "replace": False})
    out["b"] = {"reuseSuccess": reuse.get("success")}
    assert reuse.get("success"), reuse
    b.call("Draw3D.CloseScene", {"scene": scene})
    fading, t0 = [], time.monotonic()
    while time.monotonic() - t0 < 0.6:
        n = ev.status(b)["native"]
        fading.append({"t": round(time.monotonic() - t0, 3), "lastPacketBytes": n["lastPacketBytes"],
                       "packetsAccepted": n["packetsAccepted"], "framesDrawn": n["framesDrawn"]})
    time.sleep(0.5)
    nb = ev.status(b)["native"]
    time.sleep(1.5)
    nz = ev.status(b)["native"]
    gone = G.settled(b, RAW / "A13" / "b-after.png", expect_mark=False)
    early = [f for f in fading if f["lastPacketBytes"] > 160 and f["framesDrawn"] > n0["framesDrawn"]]
    out["b"].update({"lastPacketBytes": nb["lastPacketBytes"], "magentaAfter": int(G.magenta(G.rgb(gone)).sum()),
                     "packetsAcceptedDelta": nb["packetsAccepted"] - n0["packetsAccepted"],
                     "packetsAfterEmpty": nz["packetsAccepted"] - nb["packetsAccepted"],
                     "fadeSamples": fading, "geometryDrawnDuringFade": len(early)})
    assert nb["lastPacketBytes"] == 160, nb                         # the last packet is the empty one
    assert nb["packetsAccepted"] - n0["packetsAccepted"] >= 1, out["b"]
    assert nz["packetsAccepted"] == nb["packetsAccepted"], out["b"]   # exactly one empty packet, then nothing
    assert out["b"]["magentaAfter"] == 0, out["b"]
    # (c) a 2 s publish stall: no packet drawn twice, later frames show no stale marks. The DEV build exposes no
    # stall seam on the live path; the DLL's claim-once rule is exercised by the native packet tests
    # (packet_claim: a slot is claimed once; missedOpportunities counts frames without a new packet).
    a = ev.status(b)["native"]
    time.sleep(2.0)
    z = ev.status(b)["native"]
    out["c"] = {"note": "no live stall seam; idle 2 s with nothing published", "framesDrawnDelta": z["framesDrawn"] - a["framesDrawn"],
                "missedDelta": z["missedOpportunities"] - a["missedOpportunities"]}
    assert z["framesDrawn"] == a["framesDrawn"], out["c"]  # nothing redrawn from an old packet
    ev.preview(after, EVID / "A13" / "a-after.jpg")
    out["b"]["earlyFade"] = ("geometry packets drawn after CloseScene, before the empty packet" if early else
                             "not observed: no geometry packet sampled between CloseScene and the empty packet")
    record("A13", result="a PASS; b PARTIAL (empty packet, then nothing, asserted; marks early in the fade not "
           "grabbable: window grabs lag ~3 s against a 0.2 s fade); "
           "c PARTIAL (idle check only: no live stall seam)", **out)


# ---- A14 --------------------------------------------------------------------------------------------------------

def test_a14_over_budget_scene(editor, run_token):
    b, scene = editor, f"{run_token}-a14"
    # The 300 K solid-vertex budget: a sphere tessellates to 16 × 7 × 6 = 672 solid vertices (Tessellate.as), so
    # 512 spheres (the per-scene object limit) need 344 064; whole spheres are admitted in draw order up to
    # floor(300000 / 672) = 446 (solidVerts 299 712). Of the 66 after them, budgetSkipped counts only those that would
    # have drawn (on screen, partial or too small; Tessellate.Drawable): 56 on l5, the other 10 are culled anyway.
    objs = [{"id": f"s{i}", "kind": "sphere", "center": [TX - 40 + (i % 32) * 2.5, TY + 2, TZ - 20 + (i // 32) * 2.5],
             "radiusM": 0.6, "outlinePx": 0, "color": "info"} for i in range(512)]
    try:
        create(b, scene, objs, fade=0)
        G.wait_native(b, 60)
        time.sleep(3)
        s = ev.status(b)
        n = s["native"]
        p = grab(b, "A14", "over-budget", expect_mark=None)
        record("A14", result="PASS" if s["frame"]["budgetSkipped"] > 0 and n["packetsRejected"] == 0 else "FAIL",
               budgetSkipped=s["frame"]["budgetSkipped"], solidVerts=n["solidVerts"], packetsRejected=n["packetsRejected"],
               capture=str(p.relative_to(ev.ROOT)))
        # Whole objects in draw order: admission stops at the first sphere that would cross 300 K.
        assert s["frame"]["budgetSkipped"] > 0, s["frame"]
        assert n["solidVerts"] <= 300000 < n["solidVerts"] + 672, n
        assert n["packetsRejected"] == 0, n
        # The empty packet resets the count (T14 review M5): nothing visible, nothing skipped.
        b.call("Draw3D.CloseScene", {"scene": scene})
        ev.wait_status(b, lambda st: st["native"]["lastPacketBytes"] == 160, 10, "empty packet")
        after = ev.status(b)["frame"]["budgetSkipped"]
        record("A14", result="PASS" if after == 0 else "FAIL", budgetSkipped=s["frame"]["budgetSkipped"],
               solidVerts=n["solidVerts"], packetsRejected=n["packetsRejected"], budgetSkippedAfterEmpty=after,
               capture=str(p.relative_to(ev.ROOT)))
        assert after == 0, after
    finally:
        b.call("Draw3D.CloseScene", {"scene": scene})


# ---- A15 --------------------------------------------------------------------------------------------------------

def crop(im, rows, cols):
    """A region given as fractions of the grab (the lease's window size varies: 1920x1080, 1916x1050 nested)."""
    h, w = im.shape[:2]
    return im[int(rows[0] * h):int(rows[1] * h), int(cols[0] * w):int(cols[1] * w)]


# The 3D view between the top HUD and the editor's block palettes (rows 60:600, cols 300:1700 at 1920x1080).
BAND_ROWS, BAND_COLS = (60 / 1080, 600 / 1080), (300 / 1920, 1700 / 1920)


def band(im):
    return crop(im, BAND_ROWS, BAND_COLS)


def until_band_changes(b, out, previous, tries=6):
    """A settled grab whose band differs from `previous` (a scene appeared or went away)."""
    ref = band(G.rgb(previous))
    for _ in range(tries):
        p = G.settled(b, out)
        if int((np.abs(band(G.rgb(p)) - ref).max(axis=2) > 40).sum()) > 200:
            return p
        time.sleep(2.0)
    raise AssertionError(f"{out.name}: the band never changed from {Path(previous).name}")


def demo_points(objects):
    """World points that bound what a Demo input draws: box corners (yaw included), path points, sphere centre
    +- radius on each axis (a following sphere at every point of its path), ring circles (horizontal)."""
    pts = []
    by_id = {o["id"]: o for o in objects}
    for o in objects:
        k = o["kind"]
        if k == "box":
            if "min" in o:
                lo, hi = o["min"], o["max"]
                pts += [[(hi if i & 1 else lo)[0], (hi if i & 2 else lo)[1], (hi if i & 4 else lo)[2]] for i in range(8)]
            else:
                c, h, yaw = o["center"], [v / 2 for v in o["size"]], math.radians(o.get("yawDeg", 0))
                cy, sy = math.cos(yaw), math.sin(yaw)
                for i in range(8):
                    x, y, z = (h[0] if i & 1 else -h[0]), (h[1] if i & 2 else -h[1]), (h[2] if i & 4 else -h[2])
                    pts.append([c[0] + x * cy + z * sy, c[1] + y, c[2] - x * sy + z * cy])
        elif k == "path":
            pts += o["points"]
        elif k == "sphere":
            r = o.get("radiusM", 1.0)
            centres = by_id[o["follow"]["path"]]["points"] if "follow" in o else [o["center"]]
            for c in centres:
                pts += [[c[0] + dx * r, c[1] + dy * r, c[2] + dz * r]
                        for dx, dy, dz in ((1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1))]
        elif k == "ring":
            c, r = o["center"], o.get("radiusM", 1.0) * (1.5 if o.get("pulse") else 1.0)  # pulseScale.y default
            pts += [[c[0] + r * math.cos(a * math.pi / 8), c[1], c[2] + r * math.sin(a * math.pi / 8)] for a in range(16)]
    return pts


@pytest.mark.parametrize("distance", [10, 60, 1000])
@pytest.mark.parametrize("name", ["tour", "region", "route", "callout"])
def test_a15_demo_replay(editor, run_token, name, distance):
    b = editor
    scene = f"{run_token}-a15-{name}-{distance}"
    row = f"A15/{name}-{distance}"
    try:
        out = b.ok("Draw3D.Demo", {"name": name, "distanceM": distance, "scene": scene})
        ins = inspect(b, scene)
        objs = ins["objects"]
        on = [o for o in objs if o.get("state") in ("onscreen", "partial") or o.get("callout") == "shown"]
        # "Within 70% of the view" is measured on the drawn geometry, projected (demo_points). Inspect's screenBox
        # is a projected bounding sphere, which for a long flat path reaches far past the drawn geometry
        # vertically; a world-axis box of the bounds overstates a yawed demo (Demo fits a yaw-aligned box).
        scr = [p["screen"] for p in G.project(b, demo_points(out["input"]["objects"]))]
        extent = max(max(p[0] for p in scr) - min(p[0] for p in scr), max(p[1] for p in scr) - min(p[1] for p in scr))
        callouts = [o for o in objs if o["kind"] == "callout"]
        assert on, objs
        assert all(c.get("callout") == "shown" for c in callouts), callouts
        assert extent <= 0.70 + 1e-6, extent
        if distance == 10:
            assert not [w for w in out["warnings"] if "clamped" in w], out["warnings"]
        T = 1.0
        b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "manual", "timeSec": T})
        time.sleep(1.0)  # fade-ins settle
        first = grab(b, row, "demo", preview=(distance == 60))
        b.ok("Draw3D.CloseScene", {"scene": scene})
        # Window grabs lag scene changes (gates.settled); demo marks use palette colours, so the magenta check
        # cannot tell whether they are up. Wait instead until the band (the 3D view between the top HUD and the
        # block palettes, which pop up on their own) differs from the previous state: marks gone, then back.
        gone = until_band_changes(b, RAW / row / "gone.png", first)
        create(b, scene, out["input"]["objects"], fade=0)
        b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "manual", "timeSec": T})
        second = until_band_changes(b, RAW / row / "replay.png", gone)
        A, B, Z = (band(G.rgb(p)) for p in (first, second, gone))
        marks = np.abs(A - Z).max(axis=2) > 40
        # The two captures match where the marks are: of the band pixels the demo's marks changed, the share that
        # differ between demo and replay (the game's own 3D view drifts slowly; > 40 is overlay-sized).
        changed = float((np.abs(A - B).max(axis=2) > 40)[marks].mean()) if marks.any() else 1.0
        record(row, result="PASS" if marks.sum() > 200 and changed < 0.05 else "FAIL", extent=extent,
               markPx=int(marks.sum()), changedInMarks=changed, warnings=out["warnings"])
        assert marks.sum() > 200, int(marks.sum())
        assert changed < 0.05, changed
    finally:
        b.call("Draw3D.CloseScene", {"scene": scene})


# ---- A16 --------------------------------------------------------------------------------------------------------

def test_a16_unknown_build():
    pytest.skip("not tested live: needs a DEV build compiled with an empty profile table; covered by the AS [Test] "
                "UnknownBuild_NoRead (vector + unsupported_build, no DLL load, no private reads)")


# ---- A17 --------------------------------------------------------------------------------------------------------

def ease_inv(y, ease):
    if ease == "linear":
        return y
    lo, hi = 0.0, 1.0  # x²(3−2x) is monotone on [0, 1]
    for _ in range(60):
        mid = (lo + hi) / 2
        if mid * mid * (3 - 2 * mid) < y:
            lo = mid
        else:
            hi = mid
    return (lo + hi) / 2


def ease(x, kind):
    return x if kind == "linear" else x * x * (3 - 2 * x)


def follow_fraction(scene_time, D, loop, kind, start_t, delay):
    a = max(0.0, scene_time - delay)
    if a == 0:
        return start_t
    p = ease_inv(start_t, kind) + a / D
    if loop == "once":
        q = min(p, 1.0)
    elif loop == "loop":
        # A lap that has just completed shows the end, as once does at its arrival (spec 04 step 2, R75; Clock.as
        # 0c7e45c).
        q = 1.0 if p >= 1 and abs(p - round(p)) <= 1e-6 else p - math.floor(p)
    else:
        r = p - 2 * math.floor(p / 2)
        q = r if r <= 1 else 2 - r
    return ease(q, kind)


A17_CASES = [  # (loop, ease, startT, delaySec, times)
    ("once", "inOut", 0.5, 0.0, [0.0, 0.5, 1.0, 1.9, 3.0]),
    ("once", "inOut", 0.5, 1.0, [0.5, 1.0, 1.5, 2.9, 4.0]),
    ("loop", "linear", 0.5, 0.0, [0.0, 1.0, 2.0, 3.0, 5.0]),
    ("loop", "linear", 1.0, 1.0, [0.0, 0.5, 1.0, 1.5, 3.0]),
    ("pingpong", "inOut", 0.5, 0.0, [0.0, 1.5, 3.0, 4.5, 6.0]),
]


@pytest.mark.parametrize("loop,kind,start_t,delay,times", A17_CASES, ids=[f"{c[0]}-{c[2]}-d{c[3]}" for c in A17_CASES])
def test_a17_follow_matches_evaluator(editor, run_token, loop, kind, start_t, delay, times):
    b = editor
    scene = f"{run_token}-a17-{loop}-{int(start_t * 10)}-{int(delay)}"
    D = 4.0
    route = [[TX - 30, TY + 3, TZ - 10], [TX - 10, TY + 6, TZ + 10], [TX + 10, TY + 3, TZ - 10], [TX + 30, TY + 6, TZ + 10]]
    try:
        create(b, scene, [
            {"id": "r", "kind": "path", "points": route, "smooth": "catmull"},
            {"id": "s", "kind": "sphere", "radiusM": 0.8,
             "follow": {"path": "r", "durationSec": D, "loop": loop, "ease": kind, "startT": start_t, "delaySec": delay}}],
            fade=0)
        length = b.ok("Draw3D.SamplePath", {"scene": scene, "id": "r", "at": [1.0]})["lengthM"]

        def sphere_px(T, f):
            """Live sphere centre and the expected pixel of path fraction f, at manual scene time T."""
            b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "manual", "timeSec": T})
            want = b.ok("Draw3D.SamplePath", {"scene": scene, "id": "r", "at": [f]})["samples"][0]["pos"]
            proj = b.ok("Draw3D.Project", {"points": [want]})
            vp = proj["viewport"]["w"], proj["viewport"]["h"]  # the lease's game viewport (1920x1058 on a nested KWin)
            bb = objs_by_id(inspect(b, scene))["s"]["screenBox"]
            return [(bb[0] + bb[2]) / 2 * vp[0], (bb[1] + bb[3]) / 2 * vp[1]], proj["points"][0]["px"]

        rows = []
        for T in times:
            f = follow_fraction(T, D, loop, kind, start_t, delay)
            c, px = sphere_px(T, f)
            rows.append({"t": T, "fraction": f, "expectedPx": px, "spherePx": c, "errPx": math.hypot(c[0] - px[0], c[1] - px[1])})
        ok = all(r["errPx"] <= 1.0 for r in rows)
        bracket = None
        if loop == "once":
            # Arrival bracket on the live sphere: short of the end just before the spec's arrival time, at the end
            # at it and after it (spec 04: once arrives at delaySec + (1 − E⁻¹(startT)) × D and holds).
            arrive = delay + (1 - ease_inv(start_t, kind)) * D
            bracket = []
            # 0.5 s before: inOut is nearly still at the end (E'(1) = 0), so 0.1 s before is under a pixel away.
            for T in (arrive - 0.5, arrive, arrive + 0.5):
                c, end = sphere_px(T, 1.0)
                bracket.append({"t": T, "spherePx": c, "endPx": end, "distPx": math.hypot(c[0] - end[0], c[1] - end[1])})
            ok = ok and bracket[0]["distPx"] > 2.0 and bracket[1]["distPx"] <= 1.0 and bracket[2]["distPx"] <= 1.0
        b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "manual", "timeSec": times[len(times) // 2]})
        row = f"A17/{loop}-{start_t}-d{delay}"
        shot = grab(b, row, "follow", preview=True)
        record(row, result="PASS" if ok else "FAIL", lengthM=length, rows=rows, arrival=bracket,
               capture=str(shot.relative_to(ev.ROOT)))
        assert all(r["errPx"] <= 1.0 for r in rows), rows
        if bracket:
            assert bracket[0]["distPx"] > 2.0, bracket   # not yet at the end just before arrival
            assert bracket[1]["distPx"] <= 1.0 and bracket[2]["distPx"] <= 1.0, bracket  # arrives, then holds
    finally:
        b.call("Draw3D.CloseScene", {"scene": scene})


def test_a17_rate_seek_reduced(editor, run_token):
    """seek by t and timeSec, rate 0.25 and 4, reduced motion quantisation, explicit normal still exact."""
    b = editor
    scene = f"{run_token}-a17-misc"
    D = 4.0
    route = [[TX - 30, TY + 3, TZ], [TX + 30, TY + 3, TZ]]
    try:
        out = create(b, scene, [
            {"id": "r", "kind": "path", "points": route},
            {"id": "s", "kind": "sphere", "radiusM": 0.8, "follow": {"path": "r", "durationSec": D, "loop": "once", "ease": "linear"}}],
            fade=0, startPaused=True)
        r1 = b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "seek", "t": 0.5})
        assert r1["timeSec"] == pytest.approx(2.0, abs=1e-3) and r1["state"] == "paused", r1
        r2 = b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "seek", "timeSec": 1.0})
        assert r2["timeSec"] == pytest.approx(1.0, abs=1e-3), r2
        for rate in (0.25, 4):
            r = b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "rate", "rate": rate})
            assert r["rate"] == pytest.approx(rate), r
            b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "play"})
            t0 = b.ok("Draw3D.GetScene", {"scene": scene})["playback"]["timeSec"]
            time.sleep(1.0)
            t1 = b.ok("Draw3D.GetScene", {"scene": scene})["playback"]["timeSec"]
            b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "pause"})
            assert (t1 - t0) == pytest.approx(rate * 1.0, rel=0.35), (rate, t0, t1)
        # Reduced motion: the pose at 1.9 s is the pose at floor(1.9 / (D/4)) × D/4 = 1.0 s.
        b.ok("Draw3D.ApplyScene", {"scene": scene, "set": {"motion": "reduced"}})
        b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "manual", "timeSec": 1.9})
        q = objs_by_id(inspect(b, scene))["s"]["screenBox"]
        b.ok("Draw3D.ApplyScene", {"scene": scene, "set": {"motion": "normal"}})
        b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "manual", "timeSec": 1.0})
        e = objs_by_id(inspect(b, scene))["s"]["screenBox"]
        b.ok("Draw3D.SetPlayback", {"scene": scene, "action": "manual", "timeSec": 1.9})
        n = objs_by_id(inspect(b, scene))["s"]["screenBox"]
        same = max(abs(a - c) for a, c in zip(q, e))
        moved = max(abs(a - c) for a, c in zip(n, e))
        record("A17/misc", result="PASS" if same < 1e-4 and moved > 1e-3 else "FAIL", reducedVsQuantised=same,
               normalVsQuantised=moved)
        assert same < 1e-4, (q, e)
        assert moved > 1e-3, (n, e)
    finally:
        b.call("Draw3D.CloseScene", {"scene": scene})
