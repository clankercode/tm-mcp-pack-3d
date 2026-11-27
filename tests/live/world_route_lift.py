"""World-layer routes just above a road: arrow-cap depth and the centreline world test, live.

Run on a lease, in the editor on an Openplanet School mode map (School #01; no driving, nothing saved):
  TM_MCP_PORT=<port> OPENPLANET_DIR=<lease OpenplanetNext> DRAW3D_SOLO_SCHOOL_UID=<uid> \
  python3 tests/live/world_route_lift.py --label after

Reported by tm-map-pack-presentations (2026-11-27). A world-layer screen route with an arrow end cap, drawn as one
long segment, lost the far half of its core when the camera looked along it, while the arrow tip stayed. A route
0.6 m above the road also lost its lower edge, halo and chevron wings side-on.

The scene: one world-layer screen route lifted --lift metres above the School #01 start straight (--points
points along one line; 2 is one long segment), with an arrow end cap, chevrons and a halo. Four camera views at
200 m are grabbed after smooth AnimateEditorCamera moves. Note the names: the side-* views (hAngle 90) look along
the route, end-on; the along-* views (hAngle 0) see it side-on. Grabs, JPEG previews, per-grab records and the
projected route points go to docs/evidence/world-route-lift/<label>/; analysis is in that folder's notes.md.
"""
import argparse
import json
import math
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from conftest import Bridge, bridge_port  # noqa: E402
import evidence as ev  # noqa: E402

SCHOOL_UID = os.environ.get("DRAW3D_SOLO_SCHOOL_UID", "")
OUT = ev.EVIDENCE / "world-route-lift"
SCENE = "route-lift"
ROAD_Y = 42.02  # the School #01 start straight, read by the DEV picker on l6 (hit [814.8, 42.02, 751.7])


def check_uid(b):
    gm = b.ok("GetMode", {})
    if gm.get("mapUid") != SCHOOL_UID or not SCHOOL_UID:
        raise SystemExit(f"ABORT: map uid {gm.get('mapUid')!r} is not the School uid {SCHOOL_UID!r}")
    return gm


def route(a, b, lift, color="info", chevron=True, points=2):
    pts = [[round(a[i] + (b[i] - a[i]) * k / (points - 1) + (lift if i == 1 else 0), 4) for i in range(3)]
           for k in range(points)]
    obj = {"id": "run", "kind": "path", "points": pts,
           "smooth": "none", "color": color, "stroke": {"style": "screen", "widthPx": 7}, "endCap": "arrow"}
    if chevron:
        obj["dash"] = {"kind": "chevron", "onM": 8, "offM": 6, "speedMps": 0}
    return obj


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--label", required=True)
    ap.add_argument("--lift", type=float, default=0.6)
    ap.add_argument("--road-y", type=float, default=None, help="the road surface height (default: measured)")
    ap.add_argument("--points", type=int, default=2, help="route points along the same line (2: one segment)")
    a = ap.parse_args()
    port = bridge_port()
    if port is None or not os.environ.get("OPENPLANET_DIR"):
        raise SystemExit("set TM_MCP_PORT and OPENPLANET_DIR to the lease")
    b = Bridge(port)
    out = OUT / a.label
    out.mkdir(parents=True, exist_ok=True)
    mode = check_uid(b)
    st = ev.status(b)
    record = {"label": a.label, "mode": mode, "lift": a.lift, "build": st.get("build"),
              "renderer": st.get("renderer"), "views": []}
    # The School #01 loop: the start block faces -x at (832, 40, 736); the straight runs from the start
    # toward the first curve at x 768. A 64 m two-point route down its centre line (block centre +16).
    road_y = a.road_y if a.road_y is not None else ROAD_Y
    p0, p1 = (846.0, road_y, 752.0), (782.0, road_y, 752.0)
    b.call("Draw3D.CloseScene", {"scene": SCENE})
    b.ok("Draw3D.CreateScene", {"scene": SCENE, "layer": "world",
                                "objects": [route(p0, p1, a.lift, points=a.points)]})
    record["points"] = a.points
    views = [
        # side-on: the camera abeam of the route's middle, looking across it (route along x, camera along +z)
        ("side-22", {"x": 814, "y": road_y, "z": 752, "hAngle": 90, "vAngle": 22, "distance": 200}),
        ("side-12", {"x": 814, "y": road_y, "z": 752, "hAngle": 90, "vAngle": 12, "distance": 200}),
        # lengthwise: the camera behind the start, looking along the route toward the arrow
        ("along-22", {"x": 814, "y": road_y, "z": 752, "hAngle": 0, "vAngle": 22, "distance": 200}),
        ("along-12", {"x": 814, "y": road_y, "z": 752, "hAngle": 0, "vAngle": 12, "distance": 200}),
    ]
    for name, camera in views:
        b.ok("AnimateEditorCamera", {"kind": "path", "durationMs": 1200, "ease": "inOut", "keyframes": [camera]})
        time.sleep(1.8)
        png = out / f"{name}.png"
        ev.capture(b, png)  # the raw PNG stays out of git (see the evidence notes); the JPEG preview is kept
        proj = b.ok("Draw3D.Project", {"points": [list(p) for p in
                    [(p0[0] + (p1[0] - p0[0]) * t, road_y + a.lift, p0[2]) for t in [i / 16 for i in range(17)]]]})
        record["views"].append({"name": name, "camera": camera, "png": str(png), "project": proj})
        ev.preview(png, out / f"{name}.jpg")
    b.call("Draw3D.CloseScene", {"scene": SCENE})
    record["native"] = ev.status(b).get("native")
    record["modeAfter"] = check_uid(b)
    ev.write_json(out / "run.json", record)
    print(json.dumps({"out": str(out), "views": [v["name"] for v in record["views"]]}))


if __name__ == "__main__":
    main()
