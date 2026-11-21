"""Shared live-evidence helpers for gates.py and test_acceptance.py (spec 08 § Capturing evidence).

Captures are window grabs of the LEASED instance only: the game's TakeScreenshot does not include Draw3D's
end-of-frame native drawing or NanoVG. The instance is selected by TM_INSTANCE from OPENPLANET_DIR
(.../compatdata-<N>/...), never guessed. The Openplanet overlay is hidden for the grab and restored after.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
EVIDENCE = ROOT / "docs" / "evidence"
RAW = EVIDENCE / "raw"  # full-resolution PNG grabs (gitignored); committed evidence is the JPEG preview
import conftest  # same directory; pytest imports it first. tm-control-mcp sits beside the MAIN
# checkout, and a worktree's parent is .claude/worktrees/ - conftest resolves it through git.
CAPTURE = conftest.MY_PLUGINS / "tm-control-mcp" / "tools" / "tm_capture.py"


def lease_instance():
    m = re.search(r"/compatdata-(\d+)/", os.environ.get("OPENPLANET_DIR", ""))
    if not m:
        raise RuntimeError("OPENPLANET_DIR must point into a lease prefix (.../compatdata-<N>/...)")
    return int(m.group(1))


def x_env(env_bytes):
    """X environment for the game's own display: a lease may run on a nested KWin/Xwayland (:100+N), so the
    inherited desktop DISPLAY/XAUTHORITY would find no window (tmc instance_x_env does the same)."""
    env = dict(os.environ)
    game = dict(kv.split(b"=", 1) for kv in env_bytes if b"=" in kv)
    d = game.get(b"DISPLAY", b"").decode()
    if d and d != env.get("DISPLAY"):
        env["DISPLAY"] = d
        # The game's own XAUTHORITY when it has one; a nested Xwayland started without auth has none.
        xa = game.get(b"XAUTHORITY", b"").decode()
        if xa:
            env["XAUTHORITY"] = xa
        else:
            env.pop("XAUTHORITY", None)
    return env


def lease_window():
    """(pid, xid, xenv) of the leased game's main window, by TM_INSTANCE (game processes inherit it)."""
    n = lease_instance()
    for proc in Path("/proc").iterdir():
        if not proc.name.isdigit():
            continue
        try:
            cmd = (proc / "cmdline").read_bytes()
            if b"Trackmania.exe" not in cmd or not cmd.startswith(b"Z:"):
                continue
            env = (proc / "environ").read_bytes().split(b"\0")
        except OSError:
            continue
        if f"TM_INSTANCE={n}".encode() not in env:
            continue
        pid = int(proc.name)
        xenv = x_env(env)
        out = subprocess.run(["xdotool", "search", "--pid", str(pid)], capture_output=True, text=True, env=xenv).stdout.split()
        for wid in out:
            geo = subprocess.run(["xdotool", "getwindowgeometry", wid], capture_output=True, text=True, env=xenv).stdout
            if "Geometry: 1x1" not in geo:
                return pid, int(wid), xenv
    raise RuntimeError(f"no Trackmania window for TM_INSTANCE={n}")


def status(bridge):
    return bridge.ok("Draw3D.Status")


def describe(bridge):
    """The per-capture record spec 08 asks for (build, Openplanet, mode, camera, resolution, file time later)."""
    s = status(bridge)
    cam = bridge.call("GetRenderCamera", {})
    return {
        "build": s.get("build"),
        "renderer": s.get("renderer"),
        "native": {k: s.get("native", {}).get(k) for k in (
            "state", "binds", "backbufferFormat", "overlayW", "overlayH", "msaa", "framesDrawn", "drawOpportunities",
            "missedOpportunities", "packetsAccepted", "packetsRejected", "gpuMsLast", "cpuUsLast", "wrongThreadCalls")},
        "camera": cam.get("output") if cam.get("success") else None,
        "scenes": s.get("scenes"),
    }


SEEN = {}  # pixel md5 -> first file, for every grab in this run


def pixel_md5(path):
    from PIL import Image
    return hashlib.md5(Image.open(path).convert("RGB").tobytes()).hexdigest()


class StaleGrab(RuntimeError):
    pass


def capture(bridge, out, frames=1, interval_ms=500, hide_overlay=True, retries=4, stale_ok=False):
    """Window-grab the lease into `out` (a .png path, or a prefix for frames > 1). Returns the written paths.

    A live game view never repeats byte for byte (a static editor view changes ~1.4 M px between grabs 0.5 s
    apart, l5 2026-11-20), so a grab identical to ANY earlier grab in this run is the Wine/X window buffer not
    yet updated: it is retried, and StaleGrab is raised if it stays identical. stale_ok=True skips the check
    for views that legitimately repeat: the DEV depth view is deterministic (no game dither/noise), so a
    static scene under it can grab byte-identical twice."""
    for attempt in range(retries + 1):
        paths = _capture_once(bridge, out, frames, interval_ms, hide_overlay)
        if stale_ok:
            return paths
        sums = [pixel_md5(p) for p in paths]
        dupes = [(p, SEEN[h]) for p, h in zip(paths, sums) if h in SEEN] + \
                [(p, q) for i, (p, h) in enumerate(zip(paths, sums)) for q, g in zip(paths[:i], sums[:i]) if g == h]
        if not dupes:
            for p, h in zip(paths, sums):
                SEEN[h] = p
            return paths
        time.sleep(1.0 + attempt)
    raise StaleGrab(f"grab stayed byte-identical to an earlier grab: {dupes[0][0]} == {dupes[0][1]}")


def _capture_once(bridge, out, frames, interval_ms, hide_overlay):
    out = Path(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    pid, xid, xenv = lease_window()
    record = {"t0": time.time(), "before": describe(bridge), "scenesBefore": bridge.call("Draw3D.ListScenes", {}).get("output")}
    before = None
    if hide_overlay:
        before = bridge.ok("ControlOverlay", {"action": "get"})["state"]["shown"]
        if before:
            bridge.ok("ControlOverlay", {"action": "hide"})
            time.sleep(0.15)
    try:
        args = [sys.executable, "-B", str(CAPTURE), "--pid", str(pid), "--xid", str(xid), "-o", str(out)]
        if frames > 1:
            args += ["--frames", str(frames), "--interval-ms", str(interval_ms)]
        subprocess.run(args, check=True, capture_output=True, text=True, env=xenv)
    finally:
        if hide_overlay and before:
            bridge.ok("ControlOverlay", {"action": "show"})
    paths = sorted(out.parent.glob(out.stem + "*" + out.suffix)) if frames > 1 else [out]
    record.update({"t1": time.time(), "after": describe(bridge), "files": [str(p) for p in paths],
                   "scenesAfter": bridge.call("Draw3D.ListScenes", {}).get("output")})
    write_json(out.with_suffix(".json"), record)  # spec 08 per-capture record, before and after the grab
    return paths


def preview(png, dest, width=960):
    """A committed JPEG copy of a raw grab (spec 08 evidence, kept small)."""
    dest = Path(dest)
    dest.parent.mkdir(parents=True, exist_ok=True)
    from PIL import Image
    im = Image.open(png).convert("RGB")
    im.thumbnail((width, width))
    im.save(dest, quality=85)
    return dest


def write_json(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=1, default=str) + "\n")
    return path


def wait_status(bridge, pred, timeout_s, what):
    deadline = time.monotonic() + timeout_s
    last = None
    while time.monotonic() < deadline:
        last = status(bridge)
        if pred(last):
            return last
        time.sleep(0.25)
    raise AssertionError(f"timed out waiting for {what}: {json.dumps(last)[:400]}")
