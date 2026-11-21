"""T16: the gallery's DebugTextures set (DEV build only; spec 09).

Assets in docs/evidence/gallery-debugtex/<id>.{jpg,mp4,json}:
  depth-fullscreen          still - show HyperZ with the default range (no maxRangeM): sky dark blue, grey
                                    falling with distance, contour bands, the canonical marks on top.
  depth-fullscreen-occlude  still - the same with occlude: true and a magenta box half behind the pillar.
  depth-orbit               clip  - the depth view while the editor camera orbits.
  depth-inset               still - the depth view in a corner inset over the normal frame.
  color-inset               still - a scene-colour bitmap from list in an inset.

Run: TM_MCP_PORT=<port> OPENPLANET_DIR=<lease OpenplanetNext> python3 tests/live/gallery_debugtex.py [fn ...]
"""
import math
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import evidence as ev  # noqa: E402
import gallery_native as gn  # noqa: E402
import gates as G  # noqa: E402
import perf as P  # noqa: E402

OUT = ev.EVIDENCE / "gallery-debugtex"
gn.OUT = OUT
gn.RAW = ev.RAW / "gallery-debugtex"
gn.RESULTS.clear()

PROBE_BOX = {"id": "m", "kind": "box", "min": [744, 9, 808], "max": [824, 20, 822], "color": "#FF00FF",
             "fill": {"opacity": 1}}  # G8's box: straddles the pillar (z 768-800), in front of the wall
CAM = (784, 24, 784, 25, 22, 90)


def dbg(b, payload, timeout_s=20.0):
    """Queue one DebugTextures action and wait for its result (every action is a queued request)."""
    rid = b.ok("Draw3D.DebugTextures", payload)["request"]["id"]
    t0 = time.monotonic()
    while time.monotonic() - t0 < timeout_s:
        req = b.ok("Draw3D.DebugTextures", {"action": "result", "request": rid})["request"]
        if req["state"] in ("done", "failed"):
            if req["state"] != "done":
                raise AssertionError(f"DebugTextures {payload}: {req}")
            return req.get("output") or {}
        time.sleep(0.3)
    raise AssertionError(f"DebugTextures {payload} stayed queued")


def held(b):
    return (ev.status(b).get("debugTextures") or {}).get("held")


def setup(b, objects):
    G.ensure_gallery(b, G.g7_module())
    gn.scene(b, "gnd", objects)
    G.wait_native(b, 40)
    gn.editor_cam(b, *CAM)
    time.sleep(1.5)


DEV_NOTE = "DEV-only tool (Draw3D.DebugTextures): registered only in DEV builds; release builds have no such tool."


def still_depth_fullscreen(b):
    setup(b, P.CANONICAL)
    out = dbg(b, {"action": "show", "name": "HyperZ", "ttlSec": 120})
    time.sleep(1.0)
    gn.still(b, "depth-fullscreen", "Depth view, full screen (default range)",
             "show HyperZ with no maxRangeM: the game's scene depth replaces the image. " + DEV_NOTE,
             "Sky dark blue; ground and blocks grey, brighter when nearer; thin dark contour bands every 8 m of view "
             "depth; the canonical marks drawn on top in their normal colours.",
             note_fn=lambda png: {"show": out, "held": held(b), "observed": ""}, stale_ok=True)
    dbg(b, {"action": "hide"})
    gn.close(b, "gnd")


def still_depth_occlude(b):
    setup(b, [PROBE_BOX])
    out = dbg(b, {"action": "show", "name": "HyperZ", "occlude": True, "ttlSec": 120})
    time.sleep(1.0)
    gn.still(b, "depth-fullscreen-occlude", "Depth view with occlude: true",
             "The magenta box straddles the pillar (half in front, half behind) on the overlay layer; occlude: true "
             "gives every mark the world-layer depth test against the held texture. " + DEV_NOTE,
             "The pillar's grey column cuts the box where the box is behind it.",
             note_fn=lambda png: {**gn.mask_note(png, "box"), "show": out, "held": held(b), "observed": ""},
             stale_ok=True)
    dbg(b, {"action": "hide"})
    gn.close(b, "gnd")


def clip_depth_orbit(b):
    setup(b, P.CANONICAL + [PROBE_BOX])
    dbg(b, {"action": "show", "name": "HyperZ", "occlude": True, "ttlSec": 120})

    def orbit(stop, t0):
        log = []
        while not stop.is_set():
            t = time.monotonic() - t0
            h = 25 + 50 * math.sin(t * 2 * math.pi / 6)
            gn.editor_cam_fast(b, 784, 24, 784, h, 22, 90)
            log.append([round(t, 3), round(h, 2)])
            time.sleep(1 / 60)
        return log
    gn.clip(b, "depth-orbit", "Depth view while the camera orbits",
            "Full-screen depth view (occlude on) while the editor camera swings +/-50 deg around the pillar "
            "(6 s period). " + DEV_NOTE,
            "The grey shading and contours follow the geometry each frame; marks stay on their world positions "
            "and the pillar keeps cutting the box.", 6, drive=orbit)
    dbg(b, {"action": "hide"})
    gn.close(b, "gnd")


def still_depth_inset(b):
    setup(b, P.CANONICAL)
    out = dbg(b, {"action": "show", "name": "HyperZ", "mode": "depth-inset", "ttlSec": 120})
    time.sleep(1.0)
    gn.still(b, "depth-inset", "Depth inset over the normal frame",
             "show HyperZ mode: depth-inset: the same depth encoding in the bottom-right corner (default rect), "
             "the game drawn normally elsewhere. " + DEV_NOTE,
             "A grey/blue depth picture in the corner, bordered and labelled; the rest of the frame unchanged.",
             note_fn=lambda png: {"show": out, "held": held(b), "observed": ""})
    dbg(b, {"action": "hide"})
    gn.close(b, "gnd")


def still_color_inset(b):
    setup(b, [])
    listing = dbg(b, {"action": "list"})
    colour = next((e for e in listing["bitmaps"] if e.get("plausible") == "scene colour"), None)
    if colour is None:
        gn.pending("color-inset", "Colour inset", "list found no scene-colour bitmap on this lease")
        return
    out = dbg(b, {"action": "show", "offset": colour["offset"], "mode": "color-inset",
                  "rect": [0.35, 0.40, 0.70, 0.78], "ttlSec": 120})
    time.sleep(1.0)
    gn.still(b, "color-inset", "Colour inset: a scene-colour render target",
             f"show offset {colour['offset']} mode: color-inset: a scene-colour bitmap from list "
             f"({(colour.get('desc') or {}).get('formatName')}) drawn in an inset over the pillar and wall. " + DEV_NOTE,
             "The inset shows the same view, before the game's post-processing (so tone and brightness differ "
             "from the presented frame).",
             note_fn=lambda png: {"bitmap": colour, "show": out, "held": held(b), "observed": ""})
    dbg(b, {"action": "hide"})


def main():
    b = G.Bridge(G.bridge_port())
    gn.force_native(b)
    names = sys.argv[1:]
    fns = [still_depth_fullscreen, still_depth_occlude, clip_depth_orbit, still_depth_inset, still_color_inset]
    for fn in [f for f in fns if not names or f.__name__ in names]:
        try:
            fn(b)
        except Exception as e:  # noqa: BLE001 - record and keep going
            print(f"[{fn.__name__}] FAILED: {type(e).__name__}: {e}")
            gn.RESULTS.append({"id": fn.__name__, "kind": "failed", "error": f"{type(e).__name__}: {e}"})
            try:
                dbg(b, {"action": "hide"})
            except Exception:  # noqa: BLE001
                pass
            gn.close(b, "gnd")
    print("done:", [r.get("id") for r in gn.RESULTS])


if __name__ == "__main__":
    main()
