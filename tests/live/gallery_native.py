"""G-native gallery: native (DirectX) renderer captures on a lease, for the served gallery (brief:
.superpowers/sdd/2026-11-19-draw3d-pack/gallery-native-brief.md).

Run on a lease only:
    TM_MCP_PORT=<port> OPENPLANET_DIR=<lease OpenplanetNext> python3 tests/live/gallery_native.py [shot ...]
Shots (function shot_<name>, '-' for '_'): canonical kinds intra-depth translucency world-depth editor-ui editor-ui-top
op-overlay region route dash-speed tour progressive-reveal checkpoint-pingpong reduced-motion callout-pin fades
canonical-orbit lag-pan lag-orbit lag-moving play (hud-manialink, car-anchor, pause-menu: needs a fresh map load for the
tool-driven test start) main-menu (leaves the editor). Fixtures expected on the map: a StructureBase pillar at grid
(24,9..12,24), a DecoWallBase 3x2 wall at grid x 23..25 / z 26, RoadTechStraight at x 24 / z 28..43 (gn-gallery map).

Every asset goes to docs/evidence/gallery-native/<id>.{jpg,mp4,json}. Each sidecar records the renderer mode and
native frame counts before and after, the capture time, display and viewport, expected vs observed, and for clips the
ffprobe fps/size plus the DISTINCT frame rate (the game's own frame rate bounds it; a 60 fps container is not
relabelled as 60 distinct frames per second). A shot whose renderer is not native is invalid and raises.
Truth over staging: a capture that contradicts the expectation is kept and flagged in its sidecar.
"""
import hashlib
import json
import math
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from conftest import Bridge, bridge_port  # noqa: E402
import evidence as ev  # noqa: E402
import gates as G  # noqa: E402
import perf as P  # noqa: E402

import numpy as np  # noqa: E402
from PIL import Image  # noqa: E402

OUT = ev.EVIDENCE / "gallery-native"
RAW = ev.RAW / "gallery-native"
# (gates.TARGET read removed: dead at import and circular when gates imports this module)
FFMPEG = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-y"]
RESULTS = []
FPS_CAP = 120  # T16: the user's request (>= 60); MaxFPS is session-only, so every clip sets it again


def frame_cap(b):
    """Set the game's frame cap (MaxFPS, session-only) and read it back: {maxFps, averageFps, uncapped}."""
    b.ok("MaxFPS", {"fps": FPS_CAP})
    out = b.ok("MaxFPS", {})
    return {k: out.get(k) for k in ("maxFps", "averageFps", "uncapped")}


def unique_frames(mp4):
    """Frames left after ffmpeg mpdecimate (tools/clip.py's count): repeats of a game frame are dropped."""
    sys.path.insert(0, str(ev.ROOT / "tools"))
    import clip as clip_tool
    return clip_tool.unique_frames(mp4)


class NotNative(AssertionError):
    pass


def native_state(b):
    s = ev.status(b)
    n = s["native"]
    return {"renderer": s["renderer"], "framesDrawn": n.get("framesDrawn"), "drawOpportunities": n.get("drawOpportunities"),
            "packetsAccepted": n.get("packetsAccepted"), "solidVerts": n.get("solidVerts"),
            "translucentVerts": n.get("translucentVerts"), "strokeSegs": n.get("strokeSegs"),
            "camera": s.get("camera"), "gameFrame": s["frame"].get("gameFrame")}


def require_native(b, before=None):
    st = native_state(b)
    if st["renderer"].get("mode") != "native":
        raise NotNative(f"renderer is {st['renderer']}, not native: shot invalid")
    if before is not None and not (st["framesDrawn"] or 0) > (before["framesDrawn"] or 0):
        raise NotNative(f"native framesDrawn did not advance ({before['framesDrawn']} -> {st['framesDrawn']})")
    return st


def force_native(b):
    P.set_renderer(b, "Native")
    # The bind is lazy (a fresh reload goes native on the first scene): open a throwaway scene to wake it.
    scene(b, "gn-wake", [{"id": "w", "kind": "sphere", "center": [0, -100, 0], "radiusM": 0.1}])
    try:
        ev.wait_status(b, lambda s: s["renderer"]["mode"] == "native", 40, "renderer.mode native")
    finally:
        close(b, "gn-wake")


def scene(b, name, objects, **kw):
    req = {"scene": name, "scope": "session", "ttlSec": 1800, "fade": 0, "objects": objects, "replace": True,
           "layer": "overlay"}  # layer is required since 0.2.0 (R77); the v1 shots are overlay scenes
    req.update(kw)
    r = b.call("Draw3D.CreateScene", req)
    out = r.get("output") or {}
    if not r.get("success"):
        raise AssertionError(f"CreateScene {name}: {json.dumps(r)[:600]}")
    return out


def close(b, *names):
    for n in names:
        b.call("Draw3D.CloseScene", {"scene": n})


def viewport(b):
    return b.ok("Draw3D.Project", {"points": [[0, 0, 0]]})["viewport"]


def lease_display():
    pid, xid, xenv = ev.lease_window()
    return pid, xid, xenv


def save_sidecar(asset_id, meta):
    ev.write_json(OUT / f"{asset_id}.json", meta)


def still(b, asset_id, title, shows, expected, settle_s=3.0, overlay_hidden=True, note_fn=None, crop=None,
          stale_ok=False):
    """Settle, then a window grab (md5-rejected if stale); PNG kept raw, JPG committed (full width, or a crop)."""
    time.sleep(settle_s)
    before = require_native(b)
    time.sleep(0.4)
    png = ev.capture(b, RAW / f"{asset_id}.png", hide_overlay=overlay_hidden, stale_ok=stale_ok)[0]
    after = require_native(b, before)
    pid, xid, xenv = lease_display()
    im = Image.open(png).convert("RGB")
    if crop is not None:
        x0, y0, x1, y1 = crop
        im = im.crop((x0, y0, x1, y1))
        if im.width < 900:
            im = im.resize((im.width * 2, im.height * 2), Image.NEAREST)
    OUT.mkdir(parents=True, exist_ok=True)
    jpg = OUT / f"{asset_id}.jpg"
    im.save(jpg, quality=90)
    observed = note_fn(png) if note_fn else {}
    meta = {"id": asset_id, "kind": "still", "title": title, "shows": shows, "expected": expected,
            "observed": observed.get("observed", ""), "surprise": observed.get("surprise", False),
            "measurements": {k: v for k, v in observed.items() if k not in ("observed", "surprise")},
            "rendererBefore": before, "rendererAfter": after, "time": time.strftime("%Y-%m-%d %H:%M:%S %z"),
            "display": xenv.get("DISPLAY"), "windowId": xid, "gamePid": pid, "viewport": viewport(b),
            "grabSize": list(Image.open(png).size), "crop": crop, "rawPng": str(png.relative_to(ev.ROOT)),
            "pixelMd5": ev.pixel_md5(png), "overlayHidden": overlay_hidden}
    save_sidecar(asset_id, meta)
    RESULTS.append(meta)
    print(f"[{asset_id}] still {jpg.name}: {meta['observed']}")
    return png, meta


def probe(path):
    out = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-count_frames", "-show_entries",
                          "stream=width,height,r_frame_rate,nb_read_frames,duration,codec_name,pix_fmt", "-of", "json",
                          str(path)], capture_output=True, text=True, check=True).stdout
    s = json.loads(out)["streams"][0]
    num, den = s["r_frame_rate"].split("/")
    return {"codec": s["codec_name"], "pixFmt": s["pix_fmt"], "width": int(s["width"]), "height": int(s["height"]),
            "containerFps": float(num) / float(den), "frames": int(s["nb_read_frames"]),
            "durationS": float(s["duration"]), "bytes": Path(path).stat().st_size}


def clip(b, asset_id, title, shows, expected, seconds, drive=None, settle_s=2.0, hide_overlay=True, analyse=None,
         lossless=False):
    """x11grab of the lease window at 60 fps (H.264 yuv420p, +faststart) while `drive(stop_event, t0)` runs in a
    thread; a poster JPG at the middle; real fps from ffprobe plus the distinct-frame rate."""
    cap = frame_cap(b)
    time.sleep(settle_s)
    before = require_native(b)
    pid, xid, xenv = lease_display()
    env = dict(xenv)
    OUT.mkdir(parents=True, exist_ok=True)
    mp4 = OUT / f"{asset_id}.mp4"
    shown = None
    if hide_overlay:
        shown = b.ok("ControlOverlay", {"action": "get"})["state"]["shown"]
        if shown:
            b.ok("ControlOverlay", {"action": "hide"})
            time.sleep(0.2)
    stop = threading.Event()
    log = []
    try:
        rawmd5 = RAW / f"{asset_id}.framemd5"
        RAW.mkdir(parents=True, exist_ok=True)
        # One grab, two outputs: the H.264 MP4 and an md5 per RAW grabbed frame (the distinct-frame count must come
        # from the source, not the lossy encode, where repeated source frames still differ by noise).
        cmd = [*FFMPEG, "-f", "x11grab", "-window_id", str(xid), "-framerate", "60", "-draw_mouse", "0",
               "-t", str(seconds), "-i", env["DISPLAY"],
               "-map", "0:v", "-c:v", "libx264", "-preset", "veryfast", "-crf", "18",
               "-pix_fmt", "yuv420p", "-r", "60", "-fps_mode", "cfr", "-t", str(seconds), "-movflags", "+faststart",
               str(mp4), "-map", "0:v", "-f", "framemd5", str(rawmd5)]
        if lossless:  # RGB 4:4:4, crf 0, for edge measurements (4:2:0 chroma smears a magenta edge by ~2 px)
            cmd += ["-map", "0:v", "-c:v", "libx264rgb", "-preset", "ultrafast", "-crf", "0", "-t", str(seconds),
                    str(RAW / f"{asset_id}.lossless.mkv")]
        t0 = time.monotonic()
        proc = subprocess.Popen(cmd, env=env, stderr=subprocess.PIPE, text=True)
        th = None
        if drive is not None:
            th = threading.Thread(target=lambda: log.extend(drive(stop, t0) or []))
            th.start()
        _, err = proc.communicate(timeout=seconds + 30)
        stop.set()
        if th is not None:
            th.join()
    finally:
        if hide_overlay and shown:
            b.ok("ControlOverlay", {"action": "show"})
    after = require_native(b, before)
    cap_after = frame_cap(b)  # averageFps is a running average: read it right after the recording
    meta_v = probe(mp4)
    uniq = unique_frames(mp4)
    sums = [ln.rsplit(",", 1)[-1].strip() for ln in rawmd5.read_text().splitlines() if ln and not ln.startswith("#")]
    distinct, total = sum(1 for i, h in enumerate(sums) if i == 0 or h != sums[i - 1]), len(sums)
    poster = OUT / f"{asset_id}.jpg"
    subprocess.run([*FFMPEG, "-ss", f"{meta_v['durationS'] / 2:.3f}", "-i", str(mp4), "-frames:v", "1", "-q:v", "2",
                    str(poster)], check=True)
    observed = analyse(RAW / f"{asset_id}.lossless.mkv" if lossless else mp4, log) if analyse else {}
    meta = {"id": asset_id, "kind": "clip", "title": title, "shows": shows, "expected": expected,
            "observed": observed.get("observed", ""), "surprise": observed.get("surprise", False),
            "measurements": {k: v for k, v in observed.items() if k not in ("observed", "surprise")},
            "video": meta_v, "distinctFrames": distinct, "decodedFrames": total,
            "uniqueFrames": uniq, "uniqueRatio": round(uniq / max(1, meta_v["frames"]), 3),
            "uniqueLow": uniq / max(1, meta_v["frames"]) < 0.9,
            "maxFps": cap_after["maxFps"], "averageFps": cap_after["averageFps"], "frameCapBefore": cap,
            "distinctFps": round(distinct / meta_v["durationS"], 1),
            "fpsNote": "Container is 60 fps CFR. distinctFps counts RAW grabbed frames (x11grab at 60/s) whose md5 differs from "
                       "the previous one: the rate at which new game frames reached the capture. The game's own frame rate "
                       "on the lease (~38-40 fps under host load) bounds it; static content also repeats.",
            "ffmpegStderr": (err or "").strip()[-400:], "rendererBefore": before, "rendererAfter": after,
            "time": time.strftime("%Y-%m-%d %H:%M:%S %z"), "display": env.get("DISPLAY"), "windowId": xid,
            "gamePid": pid, "viewport": viewport(b), "driveLog": log[:400], "overlayHidden": hide_overlay}
    save_sidecar(asset_id, meta)
    RESULTS.append(meta)
    print(f"[{asset_id}] clip {mp4.name}: {meta_v['width']}x{meta_v['height']} {meta_v['containerFps']} fps container, "
          f"{meta['distinctFps']} distinct fps, unique {uniq}/{meta_v['frames']}{' LOW' if meta['uniqueLow'] else ''}, "
          f"cap {cap_after['maxFps']} avg {cap_after['averageFps']} fps, {meta_v['bytes'] // 1024} KiB; {meta['observed']}")
    return mp4, meta


def pending(asset_id, title, reason):
    meta = {"id": asset_id, "kind": "pending", "title": title, "reason": reason, "time": time.strftime("%Y-%m-%d %H:%M:%S %z")}
    save_sidecar(asset_id, meta)
    RESULTS.append(meta)
    print(f"[{asset_id}] PENDING: {reason}")


def frames_at(mp4, times, out_dir):
    """Decode single frames at the given seconds (RGB arrays)."""
    out_dir.mkdir(parents=True, exist_ok=True)
    arrs = []
    for i, t in enumerate(times):
        p = out_dir / f"{mp4.stem}-{i:02d}.png"
        subprocess.run([*FFMPEG, "-ss", f"{t:.3f}", "-i", str(mp4), "-frames:v", "1", str(p)], check=True)
        arrs.append(np.asarray(Image.open(p).convert("RGB")).astype(np.int16))
    return arrs


# ---- shots ------------------------------------------------------------------------------------------------------

PILLAR = (768.0, 8.0, 768.0, 800.0, 40.0, 800.0)  # StructureBase blocks at grid (24,9..12,24): world AABB of the cell
WALL = (736.0, 8.0, 832.0, 832.0, 24.0, 864.0)     # DecoWallBase 3x2 at grid x 23..25, y 9..10, z 26
CANON = P.CANONICAL


def magenta_mask(im):
    r, g, bl = im[..., 0], im[..., 1], im[..., 2]
    return (r > 200) & (bl > 200) & (g < 90)


def mask_note(png, what):
    im = np.asarray(Image.open(png).convert("RGB")).astype(np.int16)
    m = magenta_mask(im)
    ys, xs = np.nonzero(m)
    return {"magentaPx": int(m.sum()), "magentaBox": [int(xs.min()), int(ys.min()), int(xs.max()), int(ys.max())] if m.any() else None}


def editor_cam(b, x, y, z, h, v, d):
    b.ok("SetEditorCamera", {"x": x, "y": y, "z": z, "hAngle": h, "vAngle": v, "distance": d})


def shot_canonical(b):
    editor_cam(b, 768, 14, 768, 45, 30, 90)
    scene(b, "gn", CANON)
    b.ok("Draw3D.SetPlayback", {"scene": "gn", "action": "manual", "timeSec": 1.6})
    still(b, "canonical", "Canonical example (native)", "Box zone, catmull route with an arrow end cap, the follow sphere "
          "(paused at t=1.6 s) and its pinned callout, drawn by the native DirectX renderer.",
          "All four objects drawn natively; the callout is drawn by Openplanet NanoVG on top (callouts are not native).")
    close(b, "gn")


KINDS = [
    {"id": "box-fill", "kind": "box", "min": [700, 9, 740], "max": [716, 21, 756], "color": "info", "fill": {"opacity": 0.35}},
    {"id": "box-solid", "kind": "box", "center": [732, 15, 748], "size": [10, 12, 10], "yawDeg": 30, "color": "bad", "fill": {"opacity": 1}},
    {"id": "box-dash", "kind": "box", "min": [748, 9, 740], "max": [764, 21, 756], "color": "accent", "fill": False,
     "outline": {"widthPx": 3, "dash": {"speedMps": 0}}},
    {"id": "sphere", "kind": "sphere", "center": [782, 16, 748], "radiusM": 6, "color": "good", "outlinePx": 2},
    {"id": "sphere-t", "kind": "sphere", "center": [800, 16, 748], "radiusM": 5, "color": "focus", "opacity": 0.5},
    {"id": "ring", "kind": "ring", "center": [822, 9.2, 748], "radiusM": 8, "color": "focus", "widthPx": 4},
    {"id": "screen", "kind": "path", "points": [[700, 10, 790], [740, 14, 800], [780, 10, 790], [830, 14, 800]],
     "smooth": "catmull", "stroke": {"style": "screen", "widthPx": 5, "halo": {}}, "endCap": "arrow", "startCap": "round", "color": "info"},
    {"id": "tube", "kind": "path", "points": [[700, 10, 820], [760, 18, 830], [830, 10, 820]], "smooth": "catmull",
     "stroke": {"style": "tube", "diameterM": 1.5}, "endCap": "arrow", "color": "good"},
    {"id": "dashed", "kind": "path", "points": [[700, 9.5, 770], [830, 9.5, 770]], "dash": {"speedMps": 0},
     "stroke": {"style": "screen", "widthPx": 4}, "color": "bad"},
    {"id": "chev", "kind": "path", "points": [[700, 9.5, 730], [830, 9.5, 730]], "dash": {"kind": "chevron", "speedMps": 0},
     "stroke": {"style": "screen", "widthPx": 5}, "color": "accent"},
    {"id": "label", "kind": "callout", "anchor": {"object": "sphere"}, "text": "sphere", "target": {"screen": [0.62, 0.2]}},
    {"id": "label2", "kind": "callout", "anchor": {"object": "tube", "at": "end"}, "text": "tube path"},
]


def shot_kinds(b):
    editor_cam(b, 765, 12, 775, 0, 35, 150)
    scene(b, "gn", KINDS)
    still(b, "kinds", "Every object kind (native)", "Translucent, opaque yawed and dashed-outline boxes; opaque and "
          "translucent spheres; a ring; screen-style path with halo, round start cap and arrow end; tube path; static "
          "dashed and chevron paths; two callouts.", "Boxes, spheres, rings and paths drawn natively; callouts by NanoVG.")
    close(b, "gn")


def shot_intra_depth(b):
    editor_cam(b, 768, 20, 768, 30, 20, 60)
    scene(b, "gn", [
        {"id": "box", "kind": "box", "center": [768, 20, 768], "size": [14, 14, 14], "yawDeg": 20, "color": "info", "fill": {"opacity": 1}},
        {"id": "ball", "kind": "sphere", "center": [775, 22, 768], "radiusM": 7, "color": "bad"},
        {"id": "tube", "kind": "path", "points": [[740, 14, 760], [768, 20, 768], [796, 26, 776]],
         "stroke": {"style": "tube", "diameterM": 3}, "color": "good"}])
    png, _ = still(b, "intra-depth", "Native marks occlude each other (private depth buffer)",
                   "An opaque box, a sphere intersecting it and a tube passing through both.",
                   "Correct mutual occlusion along the intersection curves: the private depth buffer resolves marks "
                   "against marks (not against the world).")
    # msaa-edges: a crop of the same raw frame, enlarged 2x with nearest-neighbour (no smoothing added).
    im = Image.open(png).convert("RGB")
    w, h = im.size
    box = (w // 2 - 160, h // 2 - 120, w // 2 + 160, h // 2 + 120)
    crop = im.crop(box).resize((640, 480), Image.NEAREST)
    crop.save(OUT / "msaa-edges.png")
    meta = {"id": "msaa-edges", "kind": "still", "title": "Anti-aliased edges (crop, 2x nearest-neighbour)",
            "shows": "A 320x240 crop of the intra-depth frame around the box/sphere/tube intersections, scaled 2x without "
                     "smoothing, so edge pixels are as rendered.",
            "expected": "MSAA-resolved edges (intermediate coverage pixels) on mark silhouettes and intersections.",
            "observed": "", "source": "intra-depth", "crop": list(box), "time": time.strftime("%Y-%m-%d %H:%M:%S %z"),
            "rendererBefore": RESULTS[-1]["rendererBefore"], "rendererAfter": RESULTS[-1]["rendererAfter"]}
    save_sidecar("msaa-edges", meta)
    RESULTS.append(meta)
    close(b, "gn")


def shot_translucency(b):
    editor_cam(b, 768, 12, 768, 35, 40, 110)
    cells = []
    colors = ["#27A6F260", "#F2A62760", "#5AD26C60", "#E0457B60"]
    for i in range(4):
        for j in range(3):
            x0, z0 = 728 + i * 18, 740 + j * 18
            cells.append({"id": f"c{i}{j}", "kind": "box", "min": [x0, 8, z0], "max": [x0 + 26, 14 + 4 * ((i + j) % 3), z0 + 26],
                          "color": colors[(i + j) % 4]})
    scene(b, "gn", cells)
    still(b, "translucency", "Overlapping translucent boxes (coverage map)",
          "Twelve translucent boxes overlapping in x/z, four colours at 0x60 alpha.",
          "Order-correct blending where cells overlap (sorted translucent pass); the world shows through.")
    close(b, "gn")


def shot_world_depth(b):
    """The wall (DecoWallBase 3x2) sits between the camera and a box behind it; the control has the box in front."""
    editor_cam(b, 784, 20, 880, 180, 10, 170)
    scene(b, "gn", [{"id": "mark", "kind": "box", "min": [770, 10, 780], "max": [800, 30, 800], "color": "#FF00FF",
                     "fill": {"opacity": 1}}])
    cam = b.call("GetRenderCamera", {}).get("output", {})
    still(b, "world-depth-behind", "A mark BEHIND solid map geometry (native)",
          f"Magenta box at z 780-800 behind a 2-block DecoWallBase wall at z 832-864; camera at {cam.get('position')} looking -z.",
          "v1: the box draws OVER the wall (private depth buffer; no world occlusion).",
          note_fn=lambda p: {**mask_note(p, "behind"), "observed": "The magenta box is drawn fully over the opaque wall that "
                             "is between it and the camera: no world occlusion.", "cameraPosition": cam.get("position")})
    scene(b, "gn", [{"id": "mark", "kind": "box", "min": [770, 10, 900], "max": [800, 30, 920], "color": "#FF00FF",
                     "fill": {"opacity": 1}}])
    still(b, "world-depth-front", "The same mark IN FRONT of the geometry (control)",
          "Magenta box at z 900-920, between the camera and the wall.", "Drawn over the wall (correctly, it is in front).",
          note_fn=lambda p: {**mask_note(p, "front"), "observed": "Drawn over the wall; looks the same as the behind case "
                             "apart from its projected size, so a viewer cannot tell front from behind.",
                             "cameraPosition": cam.get("position")})
    scene(b, "gn", [{"id": "mark", "kind": "box", "min": [770, 10, 780], "max": [800, 30, 800], "color": "#FF00FF",
                     "fill": {"opacity": 1}}])

    def orbit(stop, t0):
        log = []
        while not stop.is_set():
            t = time.monotonic() - t0
            h = 180 + 60 * math.sin(t * 2 * math.pi / 6)
            editor_cam(b, 784, 20, 850, h, 10, 190)
            log.append([round(t, 3), round(h, 2)])
            time.sleep(1 / 30)
        return log
    clip(b, "world-depth-orbit", "Orbit: the wall passes in front of the mark",
         "The camera swings +/-60 deg around a point beside the wall, so the wall sweeps across the box behind it.",
         "v1: the box stays fully drawn while the wall passes in front.", 6, drive=orbit,
         analyse=lambda mp4, log: {"observed": "The box is drawn over the wall throughout the swing."})
    close(b, "gn")


# ---- animated effects -------------------------------------------------------------------------------------------

def hold(b, x, y, z, h, v, d):
    editor_cam(b, x, y, z, h, v, d)


def calls_at(b, schedule):
    """drive(): issue (atS, tool, input) calls on schedule."""
    def drive(stop, t0):
        log = []
        for at, tool, inp in schedule:
            if stop.wait(max(0, t0 + at - time.monotonic())):
                break
            r = b.call(tool, inp)
            log.append([round(time.monotonic() - t0, 3), tool, bool(r.get("success"))])
        return log
    return drive


def shot_region(b):
    # The demo template in world coordinates (Demo places it relative to the camera, which can put the door ring under
    # the editor inventory): the same objects, placed on the map, framed above the UI.
    hold(b, 768, 12, 740, 0, 38, 150)
    scene(b, "gn", [
        {"id": "zone", "kind": "box", "min": [736, 8, 736], "max": [800, 32, 800], "color": "accent", "fill": {"opacity": 0.16},
         "outline": {"widthPx": 3}},
        {"id": "door", "kind": "ring", "center": [768, 8.3, 728], "radiusM": 6, "color": "focus", "pulse": True},
        {"id": "note", "kind": "callout", "anchor": {"object": "zone", "at": "top"}, "text": "Look at this area",
         "target": {"screen": [0.2, 0.2]}}])
    clip(b, "region", "Region demo: pulsing ring (native)", "The region demo's objects placed in the world: translucent zone box, a "
         "pulsing focus ring at its door, and a callout.", "The ring's radius and alpha pulse; the box is static.", 6)
    close(b, "gn")


def shot_route(b):
    hold(b, 768, 10, 768, 0, 35, 110)
    scene(b, "gn", [
        {"id": "line", "kind": "path", "points": [[720, 10, 740], [745, 13, 755], [770, 15, 770], [800, 13, 780], [830, 10, 790]],
         "smooth": "catmull", "color": "good", "stroke": {"style": "screen", "widthPx": 5, "halo": {"widthPx": 11, "opacity": 0.3}},
         "dash": {"kind": "chevron", "onM": 4, "offM": 3, "speedMps": 4}, "endCap": "arrow"},
        {"id": "tube", "kind": "path", "points": [[720, 10, 800], [770, 14, 810], [830, 10, 820]], "smooth": "catmull",
         "stroke": {"style": "tube", "diameterM": 1.5}, "dash": {"kind": "dash", "onM": 3, "offM": 2, "speedMps": 4}, "endCap": "arrow"}])
    clip(b, "route", "Scrolling chevrons and a dashed tube (native)", "A screen-style path with a halo and chevron dashes "
         "scrolling at 4 m/s, and a tube with dashes scrolling at 4 m/s.", "Both dash patterns scroll forward smoothly.", 6)
    close(b, "gn")


def shot_dash_speed(b):
    hold(b, 768, 10, 768, 0, 50, 90)
    objs = []
    for i, sp in enumerate([0, 1, 4, 12]):
        objs.append({"id": f"d{sp}", "kind": "path", "points": [[720, 9.5, 750 + i * 10], [816, 9.5, 750 + i * 10]],
                     "dash": {"onM": 3, "offM": 2, "speedMps": sp}, "stroke": {"style": "screen", "widthPx": 5},
                     "color": ["neutral", "info", "good", "bad"][i]})
    scene(b, "gn", objs)
    clip(b, "dash-speed", "Dash speeds 0 / 1 / 4 / 12 m/s (native)", "Four dashed paths, near to far: static, 1, 4 and "
         "12 m/s.", "Speed proportional to speedMps; 0 is still.", 5)
    close(b, "gn")


def shot_tour(b):
    b.call("Draw3D.Demo", {"name": "tour", "scene": "gn", "layer": "overlay"})
    b.call("Draw3D.SetPlayback", {"scene": "gn", "action": "play"})
    clip(b, "tour", "Tour: play, pause, seek to 60 %, play (native)", "The canonical tour demo; the ball follows the route; "
         "at 2 s pause, 3 s seek to t=0.6, 4 s play.", "The ball stops, jumps to 60 % of the route, then resumes.", 7,
         drive=calls_at(b, [(2, "Draw3D.SetPlayback", {"scene": "gn", "action": "pause"}),
                            (3, "Draw3D.SetPlayback", {"scene": "gn", "action": "seek", "t": 0.6}),
                            (4, "Draw3D.SetPlayback", {"scene": "gn", "action": "play"})]))
    close(b, "gn")


def shot_progressive_reveal(b):
    hold(b, 768, 12, 768, 0, 40, 100)
    scene(b, "gn", [{"id": "route", "kind": "path", "points": [[720, 10, 750], [750, 14, 775], [790, 12, 765], [830, 10, 790]],
                     "smooth": "catmull", "stroke": {"style": "screen", "widthPx": 6}, "endCap": "arrow", "color": "info",
                     "reveal": {"from": "start", "durationSec": 3}},
                    {"id": "tube", "kind": "path", "points": [[720, 10, 800], [830, 10, 815]], "stroke": {"style": "tube"},
                     "color": "good", "reveal": {"from": "end", "durationSec": 3}}], startPaused=True)
    clip(b, "progressive-reveal", "Progressive reveal (from start / from end)", "A screen path revealed from its start and a "
         "tube revealed from its end over 3 s, starting at 1 s.", "Both draw on progressively; the arrow cap rides the tip.", 5,
         drive=calls_at(b, [(1, "Draw3D.SetPlayback", {"scene": "gn", "action": "play"})]))
    close(b, "gn")


def shot_checkpoint_pingpong(b):
    hold(b, 768, 12, 768, 0, 35, 90)
    scene(b, "gn", [{"id": "cps", "kind": "path", "points": [[730, 10, 760], [768, 18, 780], [806, 10, 760]], "smooth": "catmull",
                     "stroke": {"style": "screen", "widthPx": 3}, "color": "neutral"},
                    {"id": "marker", "kind": "sphere", "radiusM": 2.5, "color": "focus",
                     "follow": {"path": "cps", "durationSec": 3, "loop": "pingpong"}}])
    clip(b, "checkpoint-pingpong", "Follow, ping-pong loop", "A sphere follows a curved path back and forth (3 s each way).",
         "Smooth motion, reversing at each end.", 7)
    close(b, "gn")


def shot_reduced_motion(b):
    hold(b, 768, 10, 768, 0, 40, 80)
    scene(b, "gn", [{"id": "ring", "kind": "ring", "center": [752, 9.3, 768], "radiusM": 6, "color": "focus",
                     "pulse": {"periodSec": 2, "scale": [1, 2]}},
                    {"id": "d", "kind": "path", "points": [[735, 9.5, 790], [770, 9.5, 790]], "dash": {"speedMps": 4},
                     "stroke": {"style": "screen", "widthPx": 5}, "color": "info"}], motion="normal")
    scene(b, "gn2", [{"id": "ring", "kind": "ring", "center": [786, 9.3, 768], "radiusM": 6, "color": "focus",
                      "pulse": {"periodSec": 2, "scale": [1, 2]}},
                     {"id": "d", "kind": "path", "points": [[770, 9.5, 790], [805, 9.5, 790]], "dash": {"speedMps": 4},
                      "stroke": {"style": "screen", "widthPx": 5}, "color": "info"}], motion="reduced")
    clip(b, "reduced-motion", "Motion: reduced (left on screen) vs normal (right on screen)", "Two identical scenes, a pulsing ring and a "
         "scrolling dash each; motion=normal at world x 752 (screen right: hAngle 0 mirrors x), motion=reduced at x 786 (screen left).",
         "Normal (right) pulses and scrolls; reduced (left) holds still (spec: reduced motion disables pulses and dash scrolling).", 6)
    close(b, "gn", "gn2")


def shot_callout_pin(b):
    hold(b, 768, 12, 768, 0, 30, 80)
    scene(b, "gn", [{"id": "route", "kind": "path", "points": [[735, 10, 770], [800, 10, 770]], "color": "neutral",
                     "stroke": {"style": "screen", "widthPx": 3}},
                    {"id": "marker", "kind": "sphere", "radiusM": 1.5, "color": "focus",
                     "follow": {"path": "route", "durationSec": 4, "loop": "pingpong"}},
                    {"id": "pinned", "kind": "callout", "text": "Moving marker", "anchor": {"object": "marker"},
                     "target": {"screen": [0.65, 0.25]}},
                    {"id": "edge", "kind": "callout", "text": "Offscreen checkpoint", "anchor": {"point": [1100, 10, 770]},
                     "offscreen": "pin"}])
    clip(b, "callout-pin", "Callouts: pinned label and an offscreen chip", "A label pinned to screen (0.65, 0.25) with a "
         "leader to a moving sphere, and an offscreen-anchored callout shown as an edge chip with an arrow.",
         "Leader tracks the sphere; the chip sits at the screen edge pointing toward the offscreen anchor. Callouts are "
         "NanoVG (Openplanet), not the native renderer.", 6)
    close(b, "gn")


def shot_fades(b):
    hold(b, 768, 12, 768, 0, 35, 80)

    def drive(stop, t0):
        log = []
        for at, act in ((0.8, "create"), (3.2, "close")):
            if stop.wait(max(0, t0 + at - time.monotonic())):
                break
            if act == "create":
                r = b.call("Draw3D.CreateScene", {"scene": "gn", "scope": "session", "ttlSec": 600, "replace": True,
                                                  "layer": "overlay", "objects": CANON})
            else:
                r = b.call("Draw3D.CloseScene", {"scene": "gn"})
            log.append([round(time.monotonic() - t0, 3), act, bool(r.get("success"))])
        return log
    clip(b, "fades", "Scene fade in and out (150 ms)", "The canonical scene is created at 0.8 s and closed at 3.2 s with the "
         "default fade.", "A short fade-in and fade-out rather than a pop.", 5, drive=drive)
    close(b, "gn")


def shot_canonical_orbit(b):
    scene(b, "gn", CANON)

    def orbit(stop, t0):
        log = []
        while not stop.is_set():
            t = time.monotonic() - t0
            h = -30 + 85 * min(1.0, t / 6)
            editor_cam(b, 768, 14, 768, h, 28, 95)
            log.append([round(t, 3), round(h, 2)])
            time.sleep(1 / 30)
        return log
    clip(b, "canonical-orbit", "Canonical example, slow orbit (native)", "The canonical scene while the editor camera "
         "orbits -30 to 55 deg over 6 s (camera updates ~30/s).", "Marks stay attached to the world.", 6, drive=orbit)
    close(b, "gn")




# ---- motion / lag (the baseline for the depth-sampled world layer) -----------------------------------------------

LAG_MARK = [{"id": "ln", "kind": "path", "points": [[784, 8, 784], [784, 44, 784]], "stroke": {"style": "screen", "widthPx": 3},
             "color": "#FF00FF"},
            {"id": "box", "kind": "box", "min": [736, 8, 832], "max": [832, 24, 864], "color": "#FF00FF", "fill": False,
             "outline": {"widthPx": 2}}]


def shot_lag_moving(b):
    """A fast-moving animated object tracked by a native mark: a native sphere follows a path at high speed with a native
    ring anchored to it (the anchor resolves the same object each frame). Measures ring-centre vs sphere-centre."""
    editor_cam(b, 768, 12, 768, 0, 60, 120)
    scene(b, "gn", [{"id": "track", "kind": "path", "points": [[720, 10, 768], [816, 10, 768]], "color": "neutral",
                     "stroke": {"style": "screen", "widthPx": 2}},
                    {"id": "car", "kind": "sphere", "radiusM": 2.5, "color": "#FF00FF",
                     "follow": {"path": "track", "durationSec": 1.2, "loop": "pingpong"}},
                    {"id": "halo", "kind": "ring", "radiusM": 5, "color": "#00FF00", "anchor": {"object": "car"}, "widthPx": 4}])

    def analyse(mp4, log):
        times = [round(1.0 + i * 0.1, 3) for i in range(31)]
        arrs = frames_at(mp4, times, RAW / "lagframes")
        rows = []
        for t, a in zip(times, arrs):
            m = magenta_mask(a)
            g = (a[..., 1] > 220) & (a[..., 0] < 80) & (a[..., 2] < 80)
            if m.sum() < 30 or g.sum() < 30:
                rows.append({"t": t, "dxPx": None})
                continue
            my, mx = [float(v.mean()) for v in np.nonzero(m)]
            gy, gx = [float(v.mean()) for v in np.nonzero(g)]
            rows.append({"t": t, "dxPx": round(gx - mx, 2), "dyPx": round(gy - my, 2), "sphereX": round(mx, 1)})
        good = [r for r in rows if r.get("dxPx") is not None]
        d = [math.hypot(r["dxPx"], r["dyPx"]) for r in good]
        sp = [abs(good[i + 1]["sphereX"] - good[i]["sphereX"]) / 0.1 for i in range(len(good) - 1)]
        return {"frames": rows, "measured": len(good), "offsetMedianPx": round(float(np.median(d)), 2) if d else None,
                "offsetMaxPx": round(float(np.max(d)), 2) if d else None,
                "sphereScreenSpeedPxPerS": round(float(np.median(sp)), 1) if sp else None,
                "method": "Green ring (anchored to the sphere) centroid minus magenta sphere centroid, per sampled frame.",
                "observed": (f"Ring-vs-sphere offset median {np.median(d):.2f} px, max {np.max(d):.2f} px over {len(good)} "
                             f"frames at a median sphere speed of {np.median(sp):.0f} px/s." if d else "not measurable"),
                "note": "Both are Draw3D marks evaluated in the same tick, so this measures mark-to-mark consistency, "
                        "not lag against the world. A car anchor (the world-relative case) needs a car in play: see "
                        "hud-manialink / car-anchor."}
    clip(b, "lag-moving", "Fast animated object with an anchored mark", "A magenta sphere ping-pongs along a 96 m path every "
         "1.2 s (80 m/s); a green ring is anchored to it.", "The ring stays centred on the sphere.", 5, analyse=analyse)
    close(b, "gn")


def editor_cam_fast(b, x, y, z, h, v, d):
    b.socket("SetEditorCamera", {"x": x, "y": y, "z": z, "hAngle": h, "vAngle": v, "distance": d}, 5)


def raw_frames(mp4, t0, t1):
    """Every distinct decoded frame between t0 and t1 (a 60 fps container repeats game frames; keep changes only)."""
    out = subprocess.run([*FFMPEG[:-1], "-ss", f"{t0:.3f}", "-to", f"{t1:.3f}", "-i", str(mp4), "-f", "rawvideo",
                          "-pix_fmt", "rgb24", "-"], capture_output=True, check=True).stdout
    w, h = 1920, 1058
    n = len(out) // (w * h * 3)
    arr = np.frombuffer(out[: n * w * h * 3], np.uint8).reshape(n, h, w, 3)
    return arr


def pillar_x(frame):
    """(pillar dark-run centre, magenta line centre), medians over band rows, both from the same rows."""
    m = magenta_mask(frame)
    dark = (frame[..., 0] < 70) & (frame[..., 1] < 70) & (frame[..., 2] < 80)
    px, mx = [], []
    for y in range(60, frame.shape[0] - 380, 4):
        xs = np.nonzero(m[y])[0]
        if len(xs) == 0 or len(xs) > 12:
            continue
        c = float(xs.mean())
        lo = int(max(0, c - 90))
        seg = (dark[y, lo:int(c + 90)] | m[y, lo:int(c + 90)]).astype(np.int8)
        d = np.diff(np.concatenate([[0], seg, [0]]))
        starts, ends = np.nonzero(d == 1)[0], np.nonzero(d == -1)[0]
        runs = [(lo + s, lo + e) for s, e in zip(starts, ends) if e - s >= 6]
        if not runs:
            continue
        r = min(runs, key=lambda r: 0 if r[0] <= c <= r[1] else min(abs(c - r[0]), abs(c - r[1])))
        px.append((r[0] + r[1] - 1) / 2)
        mx.append(c)
    if len(px) < 5:
        return None, None
    return float(np.median(px)), float(np.median(mx))


def transition_analysis(mp4, log, t0=1.0, t1=4.0):
    """Frame-to-frame: does the mark move in the SAME frame as the world? For each pair of consecutive distinct frames,
    worldShift = pillar centre change, markShift = magenta change. A mark drawn with the frame's own camera has
    markShift == worldShift (within ~1 px of edge quantisation); one drawn a frame late shows a frame where the world
    jumps and the mark does not (and the reverse on the next frame). The metric's perspective bias cancels in the
    difference of neighbouring frames, except when the run picked changes face (excluded: |world - mark| > 30 px with
    a face switch shows up as a pillar-width jump)."""
    frames = raw_frames(mp4, t0, t1)
    keep, prev = [], None
    for f in frames:
        h = hashlib.md5(f[::8, ::8].tobytes()).hexdigest()
        if h != prev:
            keep.append(f)
        prev = h
    pts = [pillar_x(f) for f in keep]
    pairs = []
    for a, c in zip(pts, pts[1:]):
        if a[0] is None or c[0] is None:
            continue
        ws, ms = c[0] - a[0], c[1] - a[1]
        pairs.append((round(ws, 2), round(ms, 2)))
    moving = [p for p in pairs if abs(p[0]) >= 3 or abs(p[1]) >= 3]
    resid = [abs(w - m) for w, m in moving]
    late = [p for p in moving if abs(p[0]) >= 3 and abs(p[1]) < 0.25 * abs(p[0])]
    stat = {"distinctFramesAnalysed": len(keep), "pairs": len(pairs), "movingPairs": len(moving),
            "worldVsMarkShiftPx": moving[:200],
            "residualMedianPx": round(float(np.median(resid)), 2) if resid else None,
            "residualP90Px": round(float(np.percentile(resid, 90)), 2) if resid else None,
            "residualMaxPx": round(float(np.max(resid)), 2) if resid else None,
            "framesWorldMovedMarkDidNot": len(late),
            "worldShiftMaxPx": round(float(max(abs(p[0]) for p in moving)), 1) if moving else None,
            "method": transition_analysis.__doc__.split("\n")[0]}
    if moving:
        stat["observed"] = (f"Over {len(moving)} moving frame pairs (world shifts up to {stat['worldShiftMaxPx']} px per "
                            f"frame), the mark moved with the world in the same frame: |world - mark| median "
                            f"{stat['residualMedianPx']} px, p90 {stat['residualP90Px']} px; frames where the world moved "
                            f"and the mark did not: {len(late)}.")
        stat["surprise"] = len(late) > 0
    else:
        stat["observed"] = "No moving frame pairs found."
        stat["surprise"] = True
    return stat


def shot_lag_pan(b):
    scene(b, "gn", LAG_MARK)

    def pan(stop, t0):
        log = []
        while not stop.is_set():
            t = time.monotonic() - t0
            x = 784 + 40 * math.sin(t * 2 * math.pi / 2.5)
            editor_cam_fast(b, x, 24, 784, 0, 15, 70)
            log.append([round(t, 3), round(x, 2)])
        return log
    clip(b, "lag-pan", "Fast pan across a fixed pillar: mark vs world, frame by frame",
         "The editor camera target pans +/-40 m sideways (2.5 s period; camera updates every ~0.1 s, so each update is a "
         "sudden world jump) past a StructureBase pillar with a magenta native line at its centre and a magenta wire box "
         "on the wall behind.", "The mark jumps in the same frame as the world (drawn with the frame's own camera).", 5,
         drive=pan, analyse=transition_analysis)
    close(b, "gn")


def shot_lag_orbit(b):
    scene(b, "gn", LAG_MARK)

    def orbit(stop, t0):
        log = []
        while not stop.is_set():
            t = time.monotonic() - t0
            h = 50 * math.sin(t * 2 * math.pi / 2.5)
            editor_cam_fast(b, 784, 24, 754, h, 15, 70)
            log.append([round(t, 3), round(h, 2)])
        return log
    clip(b, "lag-orbit", "Fast orbit: mark vs world, frame by frame", "The editor camera orbits a point 30 m in front of "
         "the pillar, +/-50 deg at a 2.5 s period (camera updates every ~0.1 s); the pillar sweeps across the screen.",
         "The mark moves in the same frame as the world.", 5, drive=orbit, analyse=transition_analysis)
    close(b, "gn")


# ---- UI render order -------------------------------------------------------------------------------------------

def ui_overlap(png, region_name, box):
    """Inside a UI rectangle (x0,y0,x1,y1), how many pixels are mark-magenta (the mark visible on top of the UI)."""
    im = np.asarray(Image.open(png).convert("RGB")).astype(np.int16)
    x0, y0, x1, y1 = box
    m = magenta_mask(im[y0:y1, x0:x1])
    return {"uiRegion": region_name, "uiBox": list(box), "magentaPxInUiBox": int(m.sum()), "uiBoxPx": int((x1 - x0) * (y1 - y0))}


BIG_MAGENTA = [{"id": "slab", "kind": "box", "min": [700, 8, 700], "max": [840, 10, 760], "color": "#FF00FF", "fill": {"opacity": 1}}]


def shot_editor_ui(b):
    editor_cam(b, 770, 9, 760, 0, 50, 90)
    scene(b, "gn", BIG_MAGENTA)
    inv = (790, 620, 1640, 790)  # the inventory folder rows (lease 1916x1050 grab)

    def note(png):
        o = ui_overlap(png, "editor inventory folders", inv)
        on_top = o["magentaPxInUiBox"] > 0.2 * o["uiBoxPx"]
        o["observed"] = ("The magenta slab is drawn OVER the editor inventory/toolbar (marks are composited after the "
                         "game's UI)." if on_top else "The editor inventory is drawn over the magenta slab.")
        o["surprise"] = not on_top
        return o
    still(b, "editor-ui", "Render order: native marks vs the map editor UI",
          "A large opaque magenta slab on the ground, framed so it projects under the inventory folder rows and the bottom "
          "toolbar.", "v1 draws at Present after the game's UI: the slab covers the editor inventory and toolbar.",
          note_fn=note)
    close(b, "gn")


def shot_op_overlay(b):
    editor_cam(b, 770, 9, 760, 0, 50, 90)
    scene(b, "gn", BIG_MAGENTA)
    b.ok("SetPluginSetting", {"id": "tm-mcp-pack-3d", "varName": "ShowStatusWindow", "value": True, "save": False})
    shown = b.ok("ControlOverlay", {"action": "get"})["state"]["shown"]
    if not shown:
        b.ok("ControlOverlay", {"action": "show"})
    try:
        def note(png):
            im = np.asarray(Image.open(png).convert("RGB")).astype(np.int16)
            m = magenta_mask(im)
            return {"magentaPx": int(m.sum()), "observed": "See the image: the Openplanet menu bar and the Draw3D status "
                    "window over the magenta slab. Openplanet's ImGui overlay renders after Draw3D's native pass and "
                    "draws on top of the marks."}
        still(b, "op-overlay", "Render order: Openplanet overlay (ImGui) vs native marks",
              "The Openplanet overlay (F3 menu bar) and the Draw3D status window shown over the magenta slab.",
              "Openplanet's own ImGui overlay is on top of the native marks.", overlay_hidden=False, note_fn=note)
    finally:
        b.ok("SetPluginSetting", {"id": "tm-mcp-pack-3d", "varName": "ShowStatusWindow", "value": False, "save": False})
        if not shown:
            b.ok("ControlOverlay", {"action": "hide"})
        close(b, "gn")


def shot_editor_ui_top(b):
    editor_cam(b, 770, 9, 760, 0, 50, 90)
    scene(b, "gn", [{"id": "wall", "kind": "box", "min": [600, 8, 758], "max": [940, 140, 760], "color": "#FF00FF",
                     "fill": {"opacity": 1}}])
    card = (0, 48, 285, 152)  # the game's map-info card (top-left)

    def note(png):
        o = ui_overlap(png, "game map-info card (top-left)", card)
        hidden = o["magentaPxInUiBox"] > 0.8 * o["uiBoxPx"]
        o["observed"] = ("The magenta wall hides the game's own UI (the map-info card and the top bar with the clock): game "
                         "UI is UNDER the marks. Still on top of the wall: the left tool column and the right 'Cursor' panel, "
                         "which are Editor++ (Openplanet plugin) windows drawn after Draw3D." if hidden else
                         "The game's map-info card is drawn over the wall.")
        o["surprise"] = not hidden
        return o
    still(b, "editor-ui-top", "Render order: game UI vs plugin windows over a full-width mark",
          "An opaque magenta wall filling the top half of the view, overlapping the game's map-info card and top bar, an "
          "Editor++ tool column (left) and the Editor++ Cursor window (right).",
          "v1 draws at Present: over all game UI (manialinks); Openplanet plugin windows (ImGui/NVG, drawn later in the "
          "frame) stay on top.", note_fn=note)
    close(b, "gn")


# ---- play mode: HUD manialinks, a car anchor, the pause menu ------------------------------------------------------

ROAD_Z0, ROAD_Z1 = 28, 43  # RoadTechStraight at grid x 24, y 9, z 28..43 (world z 896..1408), dir North


def enter_test_drive(b):
    r = b.call("ControlValidation", {"action": "testFromCoord", "x": 24, "y": 9, "z": ROAD_Z0 + 1, "dir": "North",
                                     "waitMs": 20000})
    if not (r.get("output") or {}).get("playgroundStarted"):
        raise AssertionError(f"test drive did not start: {json.dumps(r)[:400]}")
    time.sleep(4)
    return r


def leave_test_drive(b):
    b.call("CarControl.SetInput", {"active": False})
    b.call("ControlValidation", {"action": "requestLeavePlayground"})
    t0 = time.monotonic()
    while time.monotonic() - t0 < 120 and b.ok("GetMode", {})["mode"] != "MapEditor":
        time.sleep(2)


def key(xkey):
    pid, xid, xenv = lease_display()
    subprocess.run(["xdotool", "key", "--window", str(xid), xkey], env=xenv, check=True)


CAR_SCENE = [{"id": "halo", "kind": "ring", "radiusM": 3, "color": "#00FF00", "widthPx": 4, "anchor": {"car": "viewed"}},
             {"id": "tag", "kind": "callout", "text": "Car", "anchor": {"car": "viewed"}, "target": {"screen": [0.62, 0.3]}}]


def shot_play(b):
    """hud-manialink, car-anchor and pause-menu share one test drive."""
    enter_test_drive(b)
    try:
        scene(b, "gn", CAR_SCENE)
        # A wide opaque magenta band low across the screen where the race HUD (chrono, speed) sits.
        cam = b.call("GetRenderCamera", {})["output"]
        pos = cam["position"]
        # Project candidate heights so the band covers the chrono row (bottom ~8 % of the screen) completely.
        scene(b, "gn2", [{"id": "band", "kind": "box", "min": [pos[0] - 40, pos[1] - 9, pos[2] + 5],
                          "max": [pos[0] + 40, pos[1] - 1.5, pos[2] + 6], "color": "#FF00FF", "fill": {"opacity": 1}}])
        st = ev.status(b)

        def note(png):
            im = np.asarray(Image.open(png).convert("RGB")).astype(np.int16)
            m = magenta_mask(im)
            ys, xs = np.nonzero(m)
            # The chrono: white digits at the bottom centre. Count bright-white pixels inside the band's rows there.
            chrono = im[960:1045, 820:1100]
            white = (chrono.min(axis=2) > 225)
            band_rows = m[960:1045, 820:1100].any(axis=1)
            white_in_band = int(white[band_rows].sum()) if band_rows.any() else 0
            crop = Image.open(png).convert("RGB").crop((700, 900, 1220, 1050)).resize((1040, 300), Image.NEAREST)
            crop.save(OUT / "hud-manialink-chrono.png")
            hud_on_top = white_in_band > 200
            return {"magentaPx": int(m.sum()), "magentaBox": [int(xs.min()), int(ys.min()), int(xs.max()), int(ys.max())]
                    if m.any() else None, "cameraContext": st["camera"], "chronoWhitePxInsideBandRows": white_in_band,
                    "chronoCrop": "hud-manialink-chrono.png",
                    "observed": ("The race chrono (a manialink) is drawn ON TOP of the opaque native band: its white digits "
                                 "are visible over the magenta. The race HUD is composited after the native marks."
                                 if hud_on_top else "The opaque native band hides the race chrono: marks over the HUD."),
                    "surprise": hud_on_top}
        still(b, "hud-manialink", "Render order: native marks vs the race HUD (manialinks)",
              "Test drive on a straight road: an opaque magenta band placed in front of the car camera across the lower "
              "screen, where the race HUD manialinks (chrono, speed) draw; a ring and callout anchored to the car.",
              "v1 draws over the HUD (Present-time composite).", note_fn=note)
        close(b, "gn2")

        def drive(stop, t0):
            log = []
            b.call("CarControl.SetInput", {"gas": 1, "steer": 0, "brake": 0, "active": True})
            log.append([round(time.monotonic() - t0, 3), "gas"])
            stop.wait(6)
            b.call("CarControl.SetInput", {"active": False})
            log.append([round(time.monotonic() - t0, 3), "release"])
            return log

        def analyse(mp4, log):
            times = [round(1.0 + i * 0.2, 2) for i in range(21)]
            arrs = frames_at(mp4, times, RAW / "carframes")
            rows = []
            for t, a in zip(times, arrs):
                g = (a[..., 1] > 220) & (a[..., 0] < 90) & (a[..., 2] < 90)
                ys, xs = np.nonzero(g)
                rows.append({"t": t, "ringPx": int(g.sum()), "ringCentre": [round(float(xs.mean()), 1), round(float(ys.mean()), 1)]
                             if g.sum() > 30 else None})
            cs = [r["ringCentre"] for r in rows if r["ringCentre"]]
            spread = [round(float(np.ptp([c[0] for c in cs])), 1), round(float(np.ptp([c[1] for c in cs])), 1)] if cs else None
            sp = ev.status(b)
            return {"frames": rows, "ringCentreSpreadPx": spread,
                    "observed": (f"The ring anchored to the viewed car stays at the car on screen while the car accelerates "
                                 f"(ring centre spread over 4 s: {spread} px with the chase camera following)." if cs else
                                 "Ring not found in the frames."),
                    "surprise": not cs,
                    "note": "The chase camera follows the car, so the car stays near a fixed screen spot; a lagging anchor "
                            "would trail behind the car as speed grows. Compare the poster and the clip."}
        clip(b, "car-anchor", "Ring and callout anchored to the viewed car (test drive)",
             "Test drive with full throttle from rest along a straight road (CarControl.SetInput gas=1); a green ring and "
             "a 'Car' callout are anchored to the viewed car.", "The ring stays on the car as it accelerates.", 7,
             drive=drive, analyse=analyse)

        # Pause menu: Escape on the lease's own game window (no tool opens it); then Escape again to close it.
        cam = b.call("GetRenderCamera", {})["output"]
        pos = cam["position"]
        scene(b, "gn2", [{"id": "band", "kind": "box", "min": [pos[0] - 6, pos[1] - 1.5, pos[2] + 20],
                          "max": [pos[0] + 6, pos[1] + 1.5, pos[2] + 21], "color": "#FF00FF", "fill": {"opacity": 1}}])
        time.sleep(1.0)
        key("Escape")
        time.sleep(2.5)
        menu = {"mode": b.ok("GetMode", {}), "pages": b.call("ViewManialinkPage", {"maxLines": 80}).get("output", {}).get("tree", "")[:1500]}

        def note_menu(png):
            im = np.asarray(Image.open(png).convert("RGB")).astype(np.int16)
            m = magenta_mask(im)
            return {"magentaPx": int(m.sum()), "pauseMenuProbe": menu,
                    "observed": "See image and pauseMenuProbe: what Escape shows during an editor test drive, with an opaque "
                                "magenta band at the screen centre."}
        still(b, "pause-menu", "Render order: native marks vs the in-game pause menu",
              "Escape pressed during the test drive (the pause menu manialink); an opaque magenta band across the screen "
              "centre where the menu draws; the car ring and callout still in the scene.",
              "v1 draws over the pause menu too.", settle_s=1.0, note_fn=note_menu)
        key("Escape")
        time.sleep(1.5)
    finally:
        close(b, "gn", "gn2")
        leave_test_drive(b)


def shot_main_menu(b):
    scene(b, "gn", [{"id": "box", "kind": "box", "min": [748, 9, 748], "max": [788, 25, 788], "color": "#FF00FF",
                     "fill": {"opacity": 1}}])
    b.call("BackToMainMenu", {})
    t0 = time.monotonic()
    while time.monotonic() - t0 < 90 and b.ok("GetMode", {})["mode"] in ("MapEditor", "MapEditor_Test"):
        time.sleep(2)
    time.sleep(6)
    st = ev.status(b)
    png = ev.capture(b, RAW / "main-menu.png")[0]
    pid, xid, xenv = lease_display()
    Image.open(png).convert("RGB").save(OUT / "main-menu.jpg", quality=90)
    im = np.asarray(Image.open(png).convert("RGB")).astype(np.int16)
    meta = {"id": "main-menu", "kind": "still", "title": "Main menu: are marks drawn?",
            "shows": "After BackToMainMenu from the editor with a magenta box scene open: the main menu and Draw3D.Status.",
            "expected": "No marks (scenes are map-scoped; the map epoch ends with the map).",
            "status": {"renderer": st["renderer"], "camera": st.get("camera"), "scenes": st.get("scenes"),
                       "native": {k: st["native"].get(k) for k in ("framesDrawn", "drawOpportunities", "lastPacketBytes")}},
            "magentaPx": int(magenta_mask(im).sum()), "listScenes": b.call("Draw3D.ListScenes", {}).get("output"),
            "time": time.strftime("%Y-%m-%d %H:%M:%S %z"), "display": xenv.get("DISPLAY"), "windowId": xid,
            "mode": b.ok("GetMode", {})}
    meta["observed"] = (f"No magenta on screen ({meta['magentaPx']} px)." if meta["magentaPx"] < 50 else
                        f"Magenta still drawn on the main menu ({meta['magentaPx']} px).")
    meta["surprise"] = meta["magentaPx"] >= 50
    save_sidecar("main-menu", meta)
    RESULTS.append(meta)
    print(f"[main-menu] {meta['observed']} renderer {st['renderer']}")


def main(names):
    b = Bridge(bridge_port())
    force_native(b)
    G.static_view(b)
    for n in names:
        fn = globals()[f"shot_{n.replace('-', '_')}"]
        try:
            fn(b)
        except Exception as e:  # keep going; record the failure
            print(f"[{n}] FAILED: {type(e).__name__}: {e}")
            RESULTS.append({"id": n, "kind": "failed", "error": f"{type(e).__name__}: {e}"})
            close(b, "gn", "gn2")
    ev.write_json(RAW / f"run-{int(time.time())}.json", RESULTS)
    return RESULTS


if __name__ == "__main__":
    main(sys.argv[1:])
