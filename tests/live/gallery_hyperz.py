"""HyperZ feasibility probe captures (DEV probe DLL only): native marks occluded by the game's own scene depth, sampled at
Present. Not a product test: it needs the DRAW3D_DEV_PROBE build of the DLL staged on the lease and the scratch HzProbe
plugin holding the scene depth texture (viewport bitmap +0x1640) with occlusion on (probe params mode 1).

Run on a lease only:
    TM_MCP_PORT=<port> OPENPLANET_DIR=<lease OpenplanetNext> python3 tests/live/gallery_hyperz.py [shot ...]
Shots: depth-vis behind front orbit lag-pan lag-orbit static car-anchor. Output: docs/evidence/gallery-hyperz/<id>.*
(MP4s gitignored). Each sidecar adds the probe configuration (`probe`), read back from the HzProbe log.

Frame alignment method (lag-pan, lag-orbit, static): a magenta box sits just BEHIND the StructureBase pillar, so the
pillar cuts an occlusion hole in it. In every distinct captured frame the hole's left/right edges (from the scene depth
our shader sampled) are compared with the pillar's own edges in the colour image just above and below the box (the
world the game drew in that frame). Same-frame depth: hole edge - pillar edge stays at its static value however fast
the world moves. Depth one frame stale: the offset follows the world's per-frame shift.
"""
import json
import math
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from conftest import Bridge, bridge_port  # noqa: E402
import evidence as ev  # noqa: E402
import gallery_native as gn  # noqa: E402

import numpy as np  # noqa: E402

gn.OUT = ev.EVIDENCE / "gallery-hyperz"
gn.RAW = ev.RAW / "gallery-hyperz"
OUT, RAW = gn.OUT, gn.RAW
PROBE = {}  # filled by main() from HZ_PROBE (json) for the sidecars


def mark(objs):
    return [{"id": "mark", "kind": "box", "color": "#FF00FF", "fill": {"opacity": 1}, **o} for o in objs]


OCC_BOX = mark([{"min": [744, 9, 808], "max": [824, 20, 822]}])  # behind the pillar (z 768-800), before the wall (z 832)


def with_probe(meta_path):
    p = Path(meta_path)
    m = json.loads(p.read_text())
    m["probe"] = PROBE
    p.write_text(json.dumps(m, indent=2))


def grey_dark(f):
    """The pillar's faces: dark grey front (~52,50,51) and the lit bluish side (~70,79,92); excludes grass (g >> r),
    the wall's wood and magenta."""
    mx = f.max(axis=2)
    return (mx < 110) & (f[..., 1] - f[..., 0] < 20) & (f[..., 2] - f[..., 0] < 40)


def runs(row):
    d = np.diff(np.concatenate([[0], row.astype(np.int8), [0]]))
    return list(zip(np.nonzero(d == 1)[0], np.nonzero(d == -1)[0]))


def occ_edges(f):
    """(hole left, hole right, pillar left, pillar right) in px, or None. Hole: the gap between the two largest magenta runs
    in the middle rows of the magenta band. Pillar: the grey-dark run around the hole centre, median over rows just above
    and just below the band, averaged (cancels the slant of a vertical edge in perspective)."""
    m = gn.magenta_mask(f)
    band = np.nonzero(m.sum(axis=1) > 150)[0]
    if len(band) < 20:
        return None
    top, bot = int(band.min()), int(band.max())
    hl, hr = [], []
    for y in range(top + (bot - top) // 4, bot - (bot - top) // 4, 2):
        rs = sorted(runs(m[y]), key=lambda r: r[1] - r[0], reverse=True)[:2]
        if len(rs) < 2:
            continue
        (a0, a1), (b0, b1) = sorted(rs)
        if 3 <= b0 - a1 <= 300:
            hl.append(a1 - 0.5)
            hr.append(b0 - 0.5)
    if len(hl) < 5:
        return None
    hole_l, hole_r = float(np.median(hl)), float(np.median(hr))
    c = (hole_l + hole_r) / 2
    dark = grey_dark(f)

    def pillar(rows):
        ls, rs_ = [], []
        for y in rows:
            if y < 0 or y >= f.shape[0]:
                continue
            lo = int(max(0, c - 200))
            for s, e in runs(dark[y, lo:int(c + 200)]):
                if lo + s - 1 <= c <= lo + e and e - s >= 3:
                    ls.append(lo + s - 0.5)
                    rs_.append(lo + e - 0.5)
                    break
        return (float(np.median(ls)), float(np.median(rs_))) if len(ls) >= 4 else None
    above, below = pillar(range(top - 22, top - 4)), pillar(range(bot + 5, bot + 23))
    if above is None or below is None:
        return None
    return hole_l, hole_r, (above[0] + below[0]) / 2, (above[1] + below[1]) / 2


def edge_analysis(mp4, log, t0=1.0, t1=4.0):
    frames = gn.raw_frames(mp4, t0, t1)
    keep, prev = [], None
    for fr in frames:
        h = hash(fr[::8, ::8].tobytes())
        if h != prev:
            keep.append(fr)
        prev = h
    rows = [occ_edges(fr.astype(np.int16)) for fr in keep]
    per = []
    for i, r in enumerate(rows):
        if r is None:
            continue
        hl, hr, pl, pr = r
        per.append({"i": i, "holeL": round(hl, 1), "holeR": round(hr, 1), "pillarL": round(pl, 1), "pillarR": round(pr, 1),
                    "offL": round(hl - pl, 2), "offR": round(hr - pr, 2)})
    pairs = []
    for a, b in zip(per, per[1:]):
        if b["i"] != a["i"] + 1:
            continue
        ws = ((b["pillarL"] - a["pillarL"]) + (b["pillarR"] - a["pillarR"])) / 2
        hs = ((b["holeL"] - a["holeL"]) + (b["holeR"] - a["holeR"])) / 2
        pairs.append({"worldShiftPx": round(ws, 2), "holeShiftPx": round(hs, 2), "offL": b["offL"], "offR": b["offR"]})
    moving = [p for p in pairs if abs(p["worldShiftPx"]) >= 3]
    off = [max(abs(p["offL"]), abs(p["offR"])) for p in moving]
    late = [p for p in moving if abs(p["holeShiftPx"]) < 0.5 * abs(p["worldShiftPx"])]
    stat = {"distinctFramesAnalysed": len(keep), "framesMeasured": len(per), "pairs": len(pairs), "movingPairs": len(moving),
            "pairsDetail": moving[:200],
            "edgeOffsetMedianPx": round(float(np.median(off)), 2) if off else None,
            "edgeOffsetP90Px": round(float(np.percentile(off, 90)), 2) if off else None,
            "edgeOffsetMaxPx": round(float(np.max(off)), 2) if off else None,
            "worldShiftMaxPx": round(float(max(abs(p["worldShiftPx"]) for p in moving)), 1) if moving else None,
            "framesWorldMovedHoleDidNot": len(late),
            "offsetVsShiftSlope": [round(float(np.polyfit([p["worldShiftPx"] for p in moving], [p[k] for p in moving], 1)[0]), 3)
                                   for k in ("offL", "offR")] if len(moving) >= 3 else None,
            "allFramesOffsetMedianPx": [round(float(np.median([p["offL"] for p in per])), 2),
                                        round(float(np.median([p["offR"] for p in per])), 2)] if per else None,
            "method": "Per distinct frame: occlusion-hole edges (magenta gap) minus pillar edges (grey run above and below "
                      "the box, averaged); per consecutive pair the world (pillar) shift vs the hole shift. Same-frame depth "
                      "keeps the edge offset at ~0 px at any world shift (slope of offset vs shift ~0); one-frame-stale depth offsets it by "
                      "the shift (slope ~ -1 on the trailing/leading edges)."}
    if moving:
        stat["observed"] = (f"Over {len(moving)} moving frame pairs (pillar shifts up to {stat['worldShiftMaxPx']} px/frame), "
                            f"the occlusion edge stayed on the pillar silhouette: |hole edge - pillar edge| median "
                            f"{stat['edgeOffsetMedianPx']} px, p90 {stat['edgeOffsetP90Px']} px, max {stat['edgeOffsetMaxPx']} "
                            f"px; slope of edge offset vs world shift {stat['offsetVsShiftSlope']} (stale depth: ~1); frames where the "
                            f"world moved and the hole did not: {len(late)}.")
        stat["surprise"] = len(late) > 0 or (stat["edgeOffsetP90Px"] or 0) > 3
    else:
        stat["observed"] = f"No moving frame pairs measured ({len(per)} frames measured)."
        stat["surprise"] = True
    return stat


def shot_depth_vis(b):
    """Needs probe mode 2 (visualise) set by the caller."""
    gn.editor_cam(b, 784, 20, 880, 180, 10, 170)
    gn.scene(b, "hz", mark([{"min": [770, 10, 780], "max": [800, 30, 800]}]))
    _, meta = gn.still(b, "depth-vis", "The game's scene depth at Present (probe visualiser)",
                       "The composite pass replaced by a view of the sampled scene depth texture (viewport bitmap +0x1640, "
                       "R32G8X24 1920x1058): grey = linear view depth (log scale to 2 km), 8 m contour lines, blue = the "
                       "cleared value 0 (sky); the magenta box is the mark (overlay layer, not depth-tested here).",
                       "A complete depth image of THIS view at backbuffer resolution: wall, road, stadium; sky at 0.")
    with_probe(OUT / "depth-vis.json")


def shot_behind(b):
    gn.editor_cam(b, 784, 20, 880, 180, 10, 170)
    gn.scene(b, "hz", mark([{"min": [770, 10, 780], "max": [800, 30, 800]}]))
    gn.still(b, "behind", "World layer: a mark BEHIND the wall is occluded by it",
             "Magenta box (z 780-800, y 10-30) behind a 2-block DecoWallBase wall (z 832-864, top y 24); occlusion test on.",
             "Only the part of the box above the wall top is visible.",
             note_fn=lambda p: {**gn.mask_note(p, "behind"), "observed": "The wall hides the box below its top edge; the "
                                "part above the wall (y 24-30) is drawn."})
    with_probe(OUT / "behind.json")


def shot_front(b):
    gn.editor_cam(b, 784, 20, 880, 180, 10, 170)
    gn.scene(b, "hz", mark([{"min": [770, 10, 900], "max": [800, 30, 920]}]))
    gn.still(b, "front", "World layer control: the same mark IN FRONT of the wall",
             "Magenta box at z 900-920, between the camera and the wall; occlusion test on.", "Drawn whole.",
             note_fn=lambda p: {**gn.mask_note(p, "front"), "observed": "Drawn whole over the wall (it is in front)."})
    with_probe(OUT / "front.json")


def shot_orbit(b):
    gn.scene(b, "hz", mark([{"min": [770, 10, 780], "max": [800, 30, 800]}]))

    def orbit(stop, t0):
        log = []
        while not stop.is_set():
            t = time.monotonic() - t0
            h = 180 + 60 * math.sin(t * 2 * math.pi / 6)
            gn.editor_cam_fast(b, 784, 20, 850, h, 10, 190)
            log.append([round(t, 3), round(h, 2)])
            time.sleep(1 / 30)
        return log
    gn.clip(b, "orbit", "World layer under a slow orbit: the box behind the wall",
            "The editor camera orbits +/-60 deg (6 s period) around a point in front of the wall; the magenta box behind it.",
            "The wall keeps hiding the box's lower part from every angle; it appears where the wall no longer covers it.", 6,
            drive=orbit)
    with_probe(OUT / "orbit.json")


def lag_clip(b, asset_id, title, shows, drive):
    gn.scene(b, "hz", OCC_BOX)
    gn.clip(b, asset_id, title, shows, "The occlusion hole's edges stay on the pillar's silhouette in every frame (same-frame "
            "depth).", 5, drive=drive, analyse=edge_analysis)
    with_probe(OUT / f"{asset_id}.json")


def shot_static(b):
    gn.editor_cam(b, 784, 24, 784, 0, 15, 70)
    gn.scene(b, "hz", OCC_BOX)
    time.sleep(1.5)
    png = ev.capture(b, RAW / "static.png", hide_overlay=True)[0]
    from PIL import Image
    r = occ_edges(np.asarray(Image.open(png).convert("RGB")).astype(np.int16))
    print("static edges (holeL, holeR, pillarL, pillarR):", r)
    return r


def shot_lag_pan(b):
    def pan(stop, t0):
        log = []
        while not stop.is_set():
            t = time.monotonic() - t0
            x = 784 + 12 * math.sin(t * 2 * math.pi / 2.5)
            gn.editor_cam_fast(b, x, 24, 784, 0, 15, 70)
            log.append([round(t, 3), round(x, 2)])
        return log
    lag_clip(b, "lag-pan", "World layer, fast pan: occlusion edge vs the pillar, frame by frame",
             "Magenta box just behind the StructureBase pillar (so the pillar cuts a hole in it); the editor camera target "
             "pans +/-12 m sideways at a 2.5 s period (camera updates every ~0.1 s: sudden world jumps).", pan)


def shot_lag_orbit(b):
    def orbit(stop, t0):
        log = []
        while not stop.is_set():
            t = time.monotonic() - t0
            h = 40 * math.sin(t * 2 * math.pi / 2.5)
            gn.editor_cam_fast(b, 784, 24, 754, h, 15, 70)
            log.append([round(t, 3), round(h, 2)])
        return log
    lag_clip(b, "lag-orbit", "World layer, fast orbit: occlusion edge vs the pillar, frame by frame",
             "The same box/pillar; the editor camera orbits a point 30 m in front of the pillar, +/-40 deg at a 2.5 s period, "
             "so the pillar sweeps across the screen.", orbit)


def shot_car_anchor(b):
    """Test drive: a ring anchored to the viewed car; with occlusion its far half (behind the car body) is hidden."""
    gn.enter_test_drive(b)
    try:
        gn.scene(b, "hz", [{"id": "halo", "kind": "ring", "radiusM": 2.6, "color": "#00FF00", "widthPx": 5,
                            "anchor": {"car": "viewed"}}])

        def drive(stop, t0):
            log = []
            b.call("CarControl.SetInput", {"gas": 1, "steer": 0, "brake": 0, "active": True})
            log.append([round(time.monotonic() - t0, 3), "gas"])
            stop.wait(6)
            b.call("CarControl.SetInput", {"active": False})
            log.append([round(time.monotonic() - t0, 3), "release"])
            return log
        gn.clip(b, "car-anchor", "World layer: ring anchored to the car, far half hidden by the car",
                "Test drive, full throttle from rest; a green ring (r 2.6 m) anchored to the viewed car, occlusion on.",
                "The car body hides the part of the ring behind it; the near half is drawn over the road.", 7, drive=drive)
        with_probe(OUT / "car-anchor.json")
    finally:
        gn.close(b, "hz")
        gn.leave_test_drive(b)


def main():
    global PROBE
    PROBE.update(json.loads(os.environ.get("HZ_PROBE", "{}")))
    b = Bridge(bridge_port())
    gn.force_native(b)
    names = sys.argv[1:] or ["behind", "front", "orbit", "static", "lag-pan", "lag-orbit"]
    for n in names:
        globals()["shot_" + n.replace("-", "_")](b)
    gn.close(b, "hz")


if __name__ == "__main__":
    main()
