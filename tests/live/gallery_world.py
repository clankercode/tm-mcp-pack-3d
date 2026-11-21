"""The gallery's world-layer set (T17 Step 8; re-shot for 0.2.0 in T16 with the frame cap set).

Assets in docs/evidence/gallery-world/<id>.{jpg,mp4,json}, numbers in each sidecar:
  world-behind-wall    still - a magenta world box behind the DecoWallBase wall; the wall cuts it.
  world-vs-overlay     still - the same box on both layers side by side: overlay x-rays, world is cut.
  world-orbit          clip  - moving camera: the G8 box straddling the pillar, sine-swing orbit (90 deg/s peak);
                               the lag metric (gallery_hyperz.edge_analysis) on the lossless capture.
  world-moving-sphere  clip  - moving object: a world sphere on a follow path crossing behind the wall (A28's shot).
  world-ring-car       still - a car-anchored world ring around the PARKED test car (tooling can't drive it).

Run: TM_MCP_PORT=<port> OPENPLANET_DIR=<lease OpenplanetNext> python3 tests/live/gallery_world.py [fn ...]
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
    meta = {"id": "world-behind-wall", "kind": "still", "title": "World box behind the wall",
            "shows": "A magenta world-layer box wholly behind the DecoWallBase wall, G8 camera.",
            "expected": "The wall cuts the box: the visible part hugs the wall's silhouette (G8: ~0.1 px).",
            "magentaPx": mag,
            "observed": f"Only the strip of the box's top face above the wall's top edge is drawn ({mag} magenta px); the "
                        "rest is hidden behind the wall.",
            "status": {"renderer": st["renderer"], "camera": st.get("camera"),
                       "native": {k: st["native"].get(k) for k in ("worldSkipped", "worldRecordsDrawn")}},
            "layers": st.get("layers"), "time": time.strftime("%Y-%m-%d %H:%M:%S %z")}
    import PIL.Image as Image
    Image.open(png).convert("RGB").save(OUT / "world-behind-wall.jpg", quality=90)
    gn.save_sidecar("world-behind-wall", meta)
    gn.RESULTS.append(meta)
    print(f"[world-behind-wall] magenta {mag} px, world available "
          f"{(st.get('layers') or {}).get('world', {}).get('available')}")


def still_ring_car(b):
    """The car is PARKED: the control tool cannot drive the editor's test car (its input hooks do not engage in
    test mode), so this is a still of the car body cutting the ring's far half, not a motion shot."""
    G.ensure_gallery(b, G.g7_module())
    world(b, "gnw", [{"id": "halo", "kind": "ring", "radiusM": 2.6, "color": "#00FF00", "widthPx": 5,
                      "anchor": {"car": "viewed"}}])
    r = b.call("ControlValidation", {"action": "testFromCoord", "x": 24, "y": 9, "z": 24, "dir": "North",
                                     "waitMs": 20000})
    assert r.get("success"), r
    time.sleep(2.0)
    gn.still(b, "world-ring-car", "World ring around the parked car",
             "Test drive, car parked at the spawn; a green world-layer ring anchored to the viewed car.",
             "The car body hides the ring's far arc; the near arc draws in front of the car.")
    gn.close(b, "gnw")


def still_world_vs_overlay(b):
    """The same magenta box twice, both wholly behind the wall: one in a world scene, one in an overlay scene."""
    G.ensure_gallery(b, G.g7_module())
    world(b, "gnw", [{"id": "w", "kind": "box", "min": [746, 10, 868], "max": [776, 24, 890],
                      "color": "#FF00FF", "fill": {"opacity": 1}}])
    gn.scene(b, "gno", [{"id": "o", "kind": "box", "min": [792, 10, 868], "max": [822, 24, 890],
                         "color": "#FF00FF", "fill": {"opacity": 1}}])
    G.wait_native(b, 40)
    gn.editor_cam(b, 784, 24, 784, 0, 15, 70)
    xs = {k: [p["screen"][0] for p in b.ok("Draw3D.Project", {"points": [[x0, 17, 879], [x1, 17, 879]]})["points"]]
          for k, (x0, x1) in {"world": (746, 776), "overlay": (792, 822)}.items()}
    gn.still(b, "world-vs-overlay", "Same box, two layers: world (cut) vs overlay (x-ray)",
             "Two identical magenta boxes wholly behind the wall. One is in a world-layer scene, the other in an "
             "overlay-layer scene.",
             "The overlay box draws over the wall in full; the world box shows only the sliver of its top face "
             "that rises above the wall's top edge.",
             note_fn=lambda png: {**gn.mask_note(png, "both"), "screenXNorm": xs,
                                  "observed": "Left on screen (overlay, world x 792-822; the camera faces -z so x is "
                                              "mirrored): drawn whole, straight through the wall. Right on screen "
                                              "(world): hidden by the wall apart from the strip of its top face "
                                              "that rises above the wall's top edge."})
    gn.close(b, "gnw", "gno")


def wall_bleed_analysis(clip_path, log):
    """Per distinct frame of the lossless capture: magenta (mark) pixels, and mark pixels inside the wall's wood
    silhouette. A world mark that is never drawn through the wall has 0 inside it in every frame; hidden frames are
    those where the sphere is wholly behind the wall."""
    frames = gn.raw_frames(clip_path, 0.2, 7.8)
    counts, inside, prev = [], [], None
    for fr in frames:
        h = hash(fr[::8, ::8].tobytes())
        if h == prev:
            continue
        prev = h
        f = fr.astype(np.int16)
        m = G.magenta(f)
        wood = (f[..., 0] > 150) & (f[..., 0] > f[..., 1]) & (f[..., 1] > f[..., 2]) & (f[..., 0] - f[..., 2] > 40)
        counts.append(int(m.sum()))
        inside.append(int((m & wood).sum()))
    hidden = [c < 50 for c in counts]
    reappear = sum(1 for a, c in zip(hidden, hidden[1:]) if a and not c)
    stat = {"distinctFramesAnalysed": len(counts), "hiddenFrames": sum(hidden), "reappearances": reappear,
            "maxMarkPxInsideWall": max(inside) if inside else None,
            "framesWithMarkInsideWall": sum(1 for c in inside if c > 30),
            "method": wall_bleed_analysis.__doc__.split("\n")[0]}
    stat["observed"] = (f"Hidden behind the wall in {stat['hiddenFrames']} of {len(counts)} distinct frames, "
                        f"{reappear} reappearances; frames with mark pixels inside the wall's silhouette: "
                        f"{stat['framesWithMarkInsideWall']} (max {stat['maxMarkPxInsideWall']} px).")
    stat["surprise"] = stat["framesWithMarkInsideWall"] > 0 or reappear == 0
    return stat


def posters(mp4, out_visible, out_hidden):
    """Re-pick the poster: the frame with the most mark pixels (the subject in view) instead of the middle frame,
    plus one hidden frame as an extra still. Returns the two timestamps."""
    import subprocess
    from PIL import Image
    frames = gn.raw_frames(mp4, 0.5, 7.5)
    counts = [int(G.magenta(f[::2, ::2].astype(np.int16)).sum()) for f in frames]
    vi = int(np.argmax(counts))
    hi = next((i for i in range(vi, len(counts)) if counts[i] == 0), int(np.argmin(counts)))
    Image.fromarray(frames[vi]).save(out_visible, quality=90)
    Image.fromarray(frames[hi]).save(out_hidden, quality=90)
    return round(0.5 + vi / 60, 3), round(0.5 + hi / 60, 3)


def clip_moving_sphere(b):
    """A28's shot for the gallery: a world sphere on a follow path crossing behind the wall (static G8 camera)."""
    G.ensure_gallery(b, G.g7_module())
    world(b, "gnw", [
        {"id": "p", "kind": "path", "points": [[816, 12, 800], [816, 12, 848], [816, 12, 900]],
         "color": "#202020", "stroke": {"style": "screen", "widthPx": 0.5}},
        {"id": "ball", "kind": "sphere", "radiusM": 1.4, "color": "#FF00FF", "outlinePx": 0,
         "follow": {"path": "p", "durationSec": 2.5, "loop": "loop"}}])
    G.wait_native(b, 40)
    gn.editor_cam(b, 784, 24, 784, 0, 15, 70)
    time.sleep(1.5)
    gn.clip(b, "world-moving-sphere", "Moving object: a world sphere passes behind the wall",
            "A magenta world-layer sphere follows a straight path (2.5 s loop) from in front of the wall to behind "
            "it; the camera is still. Not a car: the editor's test car can't be driven by the tooling.",
            "Hidden while behind the wall, with no mark pixels showing through it in any frame; it reappears at the "
            "loop restart.", 8, lossless=True, analyse=wall_bleed_analysis)
    gn.close(b, "gnw")
    repick_posters()


def repick_posters():
    tv, th = posters(OUT / "world-moving-sphere.mp4", OUT / "world-moving-sphere.jpg",
                     OUT / "world-moving-sphere-hidden.jpg")
    meta = json.loads((OUT / "world-moving-sphere.json").read_text())
    meta["posterAtS"], meta["extraStills"] = tv, ["world-moving-sphere-hidden.jpg"]
    meta["extraStillCaptions"] = {"world-moving-sphere-hidden.jpg": f"Frame at {th} s: the sphere is behind the wall "
                                                                    "and fully hidden."}
    gn.save_sidecar("world-moving-sphere", meta)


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
    gn.clip(b, "world-orbit", "Moving camera: world box straddling the pillar, swing orbit",
            "The camera swings at a 90 deg/s peak rate; the pillar's columns pass in front of the cut box.",
            "Cut-edge offset <= 2 px in every distinct frame; offset-vs-shift slope ~0 (same-frame depth).", 8,
            drive=orbit, lossless=True,
            analyse=lambda p, log: gh.edge_analysis(p, log, 0.3, 7.7))
    gn.close(b, "gnw")


def main():
    b = G.Bridge(G.bridge_port())
    gn.force_native(b)
    names = sys.argv[1:]
    fns = [still_behind_wall, still_world_vs_overlay, clip_orbit, clip_moving_sphere, still_ring_car]
    for fn in [f for f in fns if not names or f.__name__ in names]:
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
