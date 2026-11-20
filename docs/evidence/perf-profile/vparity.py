import sys, time, hashlib
sys.path.insert(0, '/home/xertrov/src/openplanet/my-plugins/tm-mcp-pack-3d/tests/live')
from conftest import Bridge
import evidence as ev, gates as G, perf as P
import numpy as np
from pathlib import Path
tag = sys.argv[1]
b = Bridge(30500)
SCENE = [
 {"id": "zone", "kind": "box", "min": [748, 9, 748], "max": [788, 25, 788], "color": "info", "fill": {"opacity": 0.35}, "outline": {"dash": {"speedMps": 0}}},
 {"id": "obox", "kind": "box", "center": [800, 12, 760], "size": [8, 6, 8], "yawDeg": 30, "fill": {"opacity": 1}},
 {"id": "route", "kind": "path", "points": [[720, 10, 740], [750, 12, 770], [790, 18, 780], [820, 10, 800]],
  "smooth": "catmull", "stroke": {"style": "screen", "widthPx": 5, "halo": {}}, "endCap": "arrow", "startCap": "round"},
 {"id": "dashp", "kind": "path", "points": [[730, 9, 790], [770, 14, 800], [810, 9, 790]], "dash": {"speedMps": 0}, "stroke": {"style": "screen", "widthPx": 4}},
 {"id": "chev", "kind": "path", "points": [[730, 9, 730], [800, 9, 730]], "dash": {"kind": "chevron", "speedMps": 0}, "stroke": {"style": "screen", "widthPx": 4}},
 {"id": "tube", "kind": "path", "points": [[700, 14, 700], [768, 20, 768], [840, 14, 840], [1000, 30, 1000]], "smooth": "catmull",
  "stroke": {"style": "tube", "diameterM": 1.2}, "dash": {"speedMps": 0}, "endCap": "arrow"},
 {"id": "loop", "kind": "path", "points": [[760, 30, 760], [776, 30, 760], [776, 30, 776], [760, 30, 776]], "closed": True, "stroke": {"style": "screen", "widthPx": 3}},
 {"id": "near", "kind": "path", "points": [[768, 8, 768], [600, 60, 600]], "stroke": {"style": "screen", "widthPx": 6}},
 {"id": "ring", "kind": "ring", "center": [768, 9, 768], "radiusM": 6, "color": "good"},
]
G.static_view(b); G.close(b, "t14-vp"); time.sleep(1)
r = G.scene(b, "t14-vp", SCENE); print("scene", r if not isinstance(r, dict) else {k: r[k] for k in r if k in ("ok", "rejected", "warnings")})
P.set_renderer(b, "Vector"); ev.wait_status(b, lambda s: s["renderer"]["mode"] == "vector", 20, "vector")
time.sleep(5)
out = Path('/tmp/t14bvec')
for i in range(3):
    p = ev.capture(b, out / f"{tag}-{i}.png")[0]
    im = G.rgb(p); print(tag, i, ev.pixel_md5(p), im.shape)
    time.sleep(1.5)
P.set_renderer(b, "Auto"); G.close(b, "t14-vp")
