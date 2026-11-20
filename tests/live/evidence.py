"""Shared live-evidence helpers for gates.py and test_acceptance.py (spec 08 § Capturing evidence).

Captures are window grabs of the LEASED instance only: the game's TakeScreenshot does not include Draw3D's
end-of-frame native drawing or NanoVG. The instance is selected by TM_INSTANCE from OPENPLANET_DIR
(.../compatdata-<N>/...), never guessed. The Openplanet overlay is hidden for the grab and restored after.
"""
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
CAPTURE = ROOT.parent / "tm-control-mcp" / "tools" / "tm_capture.py"


def lease_instance():
    m = re.search(r"/compatdata-(\d+)/", os.environ.get("OPENPLANET_DIR", ""))
    if not m:
        raise RuntimeError("OPENPLANET_DIR must point into a lease prefix (.../compatdata-<N>/...)")
    return int(m.group(1))


def x_env(env_bytes):
    """X environment for the game's own display: a lease may run on a nested KWin/Xwayland (:100+N), so the
    inherited desktop DISPLAY/XAUTHORITY would find no window (tmc instance_x_env does the same)."""
    env = dict(os.environ)
    for kv in env_bytes:
        if kv.startswith(b"DISPLAY="):
            d = kv.split(b"=", 1)[1].decode()
            if d and d != env.get("DISPLAY"):
                env["DISPLAY"] = d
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


def capture(bridge, out, frames=1, interval_ms=500, hide_overlay=True):
    """Window-grab the lease into `out` (a .png path, or a prefix for frames > 1). Returns the written paths."""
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
