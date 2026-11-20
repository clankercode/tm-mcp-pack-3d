"""T17 Step 8: the gallery "after" set — the G-native shots re-run with world-layer scenes.

Three assets, written next to the v1 "before" set (docs/evidence/gallery-native/):
  world-behind-wall  still — a magenta world box behind the DecoWallBase wall; the wall cuts it.
  world-ring-car     clip  — a car-anchored world ring in a test drive; the car body cuts its far half.
  world-orbit        clip  — the G8 box straddling the pillar, sine-swing orbit (90 deg/s peak); the lag
                             metric (edge_analysis) measures the cut edge under motion.
All captures go to docs/evidence/gallery-world/<id>.{jpg,mp4,json} with the numbers in the sidecar.

Run: TM_MCP_PORT=<port> OPENPLANET_DIR=<lease OpenplanetNext> python3 tests/live/gallery_world.py
"""
import json
import math
import sys
import time
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import evidence as ev  # noqa: E402
import gallery_native as gn  # noqa: E402
import gallery_hyperz as gh  # noqa: E402
import gates as G  # noqa: E402

OUT = ev.EVIDENCE / "gallery-world"
gn.OUT = OUT            # sidecars + mp4/jpg land in the world set, next to the v1 set
gn.RAW = ev.RAW / "gallery-world"
gn.RESULTS.clear()

BOX_BEHIND = [{"id": "box", "kind": "box", "min": [770, 10, 868], "max": [798, 24, 890],
               "color": "#FF00FF", "fill": {"opacity": 1}}]  # wholly north of the wall (z 832-864)


def world(b, name, objects):
    r = b.call("Draw3D.CreateScene", {"scene": name, "scope": "session", "ttlSec": 900, "replace": True,
                                      "layer": "world", "objects": objects})
    assert r.get("success"), r
    return r["output"]


def still_behind_wall(b):
    gn.RAW.mkdir(parents=True, exist_ok=True)
    OUT.mkdir(parents=True, exist_ok=True)
    G.ensure_gallery(b, G.g7_module())
    world(b, "gnw", BOX_BEHIND)
    G.wait_native(b, 40)
    gn.editor_cam(b, 784, 24, 784, 0, 15, 70)
    time.sleep(1.5)
    st = ev.status(b)
    import PIL.Image as Image
    png = ev.capture(b, gn.RAW / "world-behind-wall.png", hide_overlay=True)[0]
    im = np.asarray(Image.open(png).convert("RGB")).astype(np.int16)
    mag = int(gn.magenta_mask(im).sum())
    meta = {"id": "world-behind-wall", "kind": "still", "title": "World box behind the wall (after)",
            "shows": "A magenta world-layer box wholly behind the DecoWallBase wall, G8 camera.",
            "expected": "The wall cuts the box: the visible part hugs the wall's silhouette (G8: ~0.1 px).",
            "magentaPx": mag,
            "status": {"renderer": st["renderer"], "camera": st.get("camera"),
                       "native": {k: st["native"].get(k) for k in ("worldSkipped", "worldRecordsDrawn")}},
            "layers": st.get("layers"), "time": time.strftime("%Y-%m-%d %H:%M:%S %z")}
    import PIL.Image as Image
    Image.open(png).convert("RGB").save(OUT / "world-behind-wall.jpg", quality=90)
    gn.save_sidecar("world-behind-wall", meta)
    gn.RESULTS.append(meta)
    print(f"[world-behind-wall] magenta {mag} px, world available "
          f"{(st.get('layers') or {}).get('world', {}).get('available')}")


def clip_ring_car(b):
    G.ensure_gallery(b, G.g7_module())
    world(b, "gnw", [{"id": "halo", "kind": "ring", "radiusM": 2.6, "color": "#00FF00", "widthPx": 5,
                      "anchor": {"car": "viewed"}}])
    r = b.call("ControlValidation", {"action": "testFromCoord", "x": 24, "y": 9, "z": 24, "dir": "North",
                                     "waitMs": 20000})
    assert r.get("success"), r
    time.sleep(2.0)

    def gas(stop, t0):
        b.call("CarControl.SetInput", {"gas": 1, "steer": 0, "brake": 0, "active": True})
        stop.wait(6)
        b.call("CarControl.SetInput", {"active": False})
        return [[round(time.monotonic() - t0, 3), "gas"]]
    gn.clip(b, "world-ring-car", "World ring around the car (after): the car body cuts its far half",
            "Test drive; a world-layer ring anchored to the viewed car.",
            "The hidden arc follows the car's silhouette with no lag (v1 drew it over the car).", 8,
            drive=gas, lossless=True)
    gn.close(b, "gnw")


def clip_orbit(b):
    G.ensure_gallery(b, G.g7_module())
    world(b, "gnw", [G.G8_BOX])
    G.wait_native(b, 40)

    def orbit(stop, t0):
        log = []
        while not stop.is_set():
            t = time.monotonic() - t0
            gn.editor_cam_fast(b, 784, 24, 784, 40.0 * math.sin(t * 2 * math.pi / 2.8), 15, 70)
            log.append([round(t, 3)])
            time.sleep(1 / 60)
        return log
    gn.clip(b, "world-orbit", "World box straddling the pillar, swing orbit (after)",
            "The camera swings at a 90 deg/s peak rate; the pillar's columns pass in front of the cut box.",
            "Cut-edge offset <= 2 px in every distinct frame; offset-vs-shift slope ~0 (same-frame depth).", 8,
            drive=orbit, lossless=True,
            analyse=lambda p, log: gh.edge_analysis(p, log, 0.3, 7.7))
    gn.close(b, "gnw")


def main():
    b = G.Bridge(G.bridge_port())
    for fn in (still_behind_wall, clip_ring_car, clip_orbit):
        try:
            fn(b)
        except Exception as e:  # noqa: BLE001 - record and keep going
            print(f"[{fn.__name__}] FAILED: {type(e).__name__}: {e}")
            gn.RESULTS.append({"id": fn.__name__, "kind": "failed", "error": f"{type(e).__name__}: {e}"})
    gn.save_sidecar("run-world", {"id": "run-world", "kind": "run", "results": gn.RESULTS,
                                  "time": time.strftime("%Y-%m-%d %H:%M:%S %z")})
    print("done:", [r.get("id") for r in gn.RESULTS])


if __name__ == "__main__":
    main()
