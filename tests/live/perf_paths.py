"""Producer cost vs path point count: recorded-car-path-like screen strokes with a moving dash and a reveal.

Run on a lease, in the editor on an Openplanet School mode map (no driving, nothing submitted):
  TM_MCP_PORT=<port> OPENPLANET_DIR=<lease OpenplanetNext> DRAW3D_SOLO_SCHOOL_UID=<uid> \
  python3 tests/live/perf_paths.py --label before [--counts 40,300,600,1000] [--paths 3]

For each point count N, --paths paths of N points (a wavy loop on the road plane near the spawn) are drawn with a
screen stroke, a moving dash and a reveal, then Status.frame (evalUs / publishUs / renderUs, per-sample LAST values)
is sampled twice: camera static, and camera orbiting (an in-game AnimateEditorCamera orbit at 30 deg/s, smooth; the
run aborts if the animation is not still running at the end of the sample). Medians, fps (game frames per
wall second) and D3Stats draw counts go to docs/evidence/perf-paths/<label>.json and a markdown table.
"""
import argparse
import json
import math
import os
import statistics
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from conftest import Bridge, bridge_port  # noqa: E402
import evidence as ev  # noqa: E402

SCHOOL_UID = os.environ.get("DRAW3D_SOLO_SCHOOL_UID", "")
OUT = ev.EVIDENCE / "perf-paths"
SCENE = "perf-paths"
CENTER = (845.0, 42.2, 752.0)  # School #01 spawn area (road surface ~ y 42)


def path_points(n, k, closed=False):
    """A car-path-like loop: 60 m x 30 m ellipse with lateral wiggle, lifted slightly off the road; k offsets it."""
    cx, cy, cz = CENTER
    pts = []
    for i in range(n):
        t = 2 * math.pi * i / n
        r = 1 + 0.08 * math.sin(7 * t + k)
        x = cx - 30 + k * 4 + 30 * r * math.cos(t)
        z = cz + 15 * r * math.sin(t)
        y = cy + 0.3 + 0.4 * math.sin(3 * t + k)
        pts.append([round(x, 3), round(y, 3), round(z, 3)])
    return pts


def scene_objects(n, paths, chevron, static=False, reveal_sec=3.0):
    objs = []
    for k in range(paths):
        if static:
            objs.append({"id": f"p{k}", "kind": "path", "points": path_points(n, k), "smooth": "none",
                         "color": ["accent", "good", "info", "focus", "bad", "neutral"][k % 6], "stroke": {"style": "screen", "widthPx": 6},
                         "dash": False})
            continue
        dash = {"kind": "chevron", "onM": 1.5, "offM": 2.5, "speedMps": 6} if chevron else \
            {"kind": "dash", "onM": 2, "offM": 1.5, "speedMps": 8}
        objs.append({"id": f"p{k}", "kind": "path", "points": path_points(n, k), "smooth": "none",
                     "color": ["accent", "good", "info", "focus", "bad", "neutral"][k % 6],
                     "stroke": {"style": "screen", "widthPx": 6}, "dash": dash,
                     "reveal": {"durationSec": reveal_sec, "from": "start"}})
    return objs


def check_uid(b):
    gm = b.ok("GetMode", {})
    if gm.get("mapUid") != SCHOOL_UID or not SCHOOL_UID:
        raise SystemExit(f"ABORT: map uid {gm.get('mapUid')!r} is not the School uid {SCHOOL_UID!r}")
    return gm


def cam(b, h, v=35, d=70):
    b.socket("SetEditorCamera", {"x": CENTER[0] - 30, "y": CENTER[1], "z": CENTER[2], "hAngle": h, "vAngle": v,
                                 "distance": d}, 5)


def status(b):
    return ev.status(b)


def sample(b, seconds=6.0):
    s0 = status(b)
    t0 = time.monotonic()
    rows = []
    while time.monotonic() - t0 < seconds:
        s = status(b)
        rows.append({"frame": s["frame"], "native": s.get("native") or {}})
        time.sleep(0.2)
    s1 = status(b)
    dt = time.monotonic() - t0
    med = lambda k: statistics.median(r["frame"][k] for r in rows)
    p95 = lambda k: sorted(r["frame"][k] for r in rows)[int(0.95 * (len(rows) - 1))]
    frames = int(s1["frame"]["gameFrame"]) - int(s0["frame"]["gameFrame"])
    n0, n1 = s0.get("native") or {}, s1.get("native") or {}
    return {"fps": round(frames / dt, 1), "evalUs": med("evalUs"), "publishUs": med("publishUs"),
            "publishP95Us": p95("publishUs"), "renderUs": med("renderUs"),
            "framesDrawn": n1.get("framesDrawn", 0) - n0.get("framesDrawn", 0),
            "budgetSkipped": s1["frame"].get("budgetSkipped"), "samples": len(rows),
            "cache": {k: s1["frame"].get(k) for k in ("cacheHits", "cacheMisses", "reusedBodies", "slicesChanged") if k in s1["frame"]}}


def orbiting(b, seconds, dps=30.0):
    """A smooth in-game orbit (AnimateEditorCamera kind:orbit, untilStopped) around the paths while sampling.
    The game animates the camera every frame itself, so the measurement carries no per-frame socket traffic and
    the motion is smooth. Fails if the animation was interrupted before the sample ended (not a moving camera)."""
    start = b.ok("AnimateEditorCamera", {"kind": "orbit", "center": {"x": CENTER[0] - 30, "y": CENTER[1], "z": CENTER[2]},
                                         "distance": 70, "vAngle": 35, "untilStopped": True, "degreesPerSecond": dps,
                                         "blendMs": 600})
    anim_id = start.get("id")
    time.sleep(1.0)  # past the blend-in
    try:
        row = sample(b, seconds)
        st = b.call("AnimateEditorCamera", {"action": "status"}).get("output") or {}
        running = st.get("running") is True and (st.get("active") or {}).get("id") == anim_id
        act = st.get("active") or {}
        row["orbit"] = {"id": anim_id, "degreesPerSecond": dps, "runningAtEnd": running,
                        "animFrames": act.get("frames"), "animElapsedMs": act.get("elapsedMs"),
                        "animFps": round(1000.0 * act["frames"] / act["elapsedMs"], 1) if act.get("elapsedMs") else None}
        if not running:
            raise SystemExit(f"orbit animation not running at the end of the sample: {json.dumps(st)[:400]}")
        return row
    finally:
        b.call("AnimateEditorCamera", {"action": "stop"})


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--label", required=True)
    ap.add_argument("--counts", default="40,300,600,1000")
    ap.add_argument("--paths", type=int, default=3)
    ap.add_argument("--chevron", action="store_true")
    ap.add_argument("--seconds", type=float, default=6.0)
    ap.add_argument("--static", action="store_true", help="no dash, no reveal (the cache-hit control)")
    ap.add_argument("--reveal-sec", type=float, default=3.0, help="reveal duration (60: sample while revealing)")
    a = ap.parse_args()
    b = Bridge(bridge_port())
    result = {"label": a.label, "mode": check_uid(b), "paths": a.paths, "chevron": a.chevron, "static": a.static,
              "revealSec": a.reveal_sec,
              "rows": []}
    b.ok("MaxFPS", {"fps": 120})
    cam(b, 45)
    time.sleep(1.0)
    b.call("Draw3D.CloseScene", {"scene": SCENE})
    result["empty"] = {"static": sample(b, a.seconds)}
    for n in [int(x) for x in a.counts.split(",")]:
        r = b.call("Draw3D.CreateScene", {"scene": SCENE, "layer": "world", "replace": True,
                                          "objects": scene_objects(n, a.paths, a.chevron, a.static, a.reveal_sec)}, timeout=30)
        if not r.get("success"):
            raise SystemExit(f"CreateScene N={n} failed: {json.dumps(r)[:600]}")
        cam(b, 45)
        time.sleep(2.0)
        row = {"points": n, "static": sample(b, a.seconds), "orbit": orbiting(b, a.seconds)}
        result["rows"].append(row)
        print(f"[perf] N={n:5d} x{a.paths}: static fps {row['static']['fps']:6.1f} publish {row['static']['publishUs']:9.1f} us"
              f" | orbit fps {row['orbit']['fps']:6.1f} publish {row['orbit']['publishUs']:9.1f} us"
              f" (p95 {row['orbit']['publishP95Us']:.0f}, anim {row['orbit']['orbit']['animFps']} fps) eval {row['orbit']['evalUs']:.0f}"
              f" skipped {row['orbit']['budgetSkipped']} cache {row['orbit']['cache']}",
              flush=True)
    b.call("Draw3D.CloseScene", {"scene": SCENE})
    result["modeAfter"] = check_uid(b)
    OUT.mkdir(parents=True, exist_ok=True)
    ev.write_json(OUT / f"{a.label}.json", result)


if __name__ == "__main__":
    main()
