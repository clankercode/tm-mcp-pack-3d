#!/usr/bin/env python3
"""Record a Trackmania window and collect evidence for the demo gallery.

Orbit recipes use fromDeg, toDeg, updatesPerS (integer, 1–60), and an input
object with fixed camera arguments. Each update sets hAngle on tool (default
SetEditorCamera); the last update reaches toDeg before capture ends.
"""

import argparse
from datetime import datetime, timezone
from fractions import Fraction
import json
import math
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import threading
import time


ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "tools" / "clips.json"
BRIDGE = "../tm-control-mcp/tools/call.py"
WINDOW_SCRIPT = Path("~/.claude-api/skills/running-trackmania-on-x-boss/scripts/capture-instance-window.sh")
DISPLAY = ":0"
FPS = 60
DEFAULT_PORT = 30500
DEFAULT_INSTANCE = 5
FFMPEG = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-y"]


class ClipError(Exception):
    pass


def finite_number(value):
    return type(value) in (int, float) and -math.inf < value < math.inf


def validate_call(entry, path):
    if (not isinstance(entry, dict) or not isinstance(entry.get("tool"), str)
            or not re.fullmatch(r"[A-Za-z][\w.]*", entry["tool"])
            or not isinstance(entry.get("input"), dict)):
        raise ValueError(f"{path}: expected a tool name and an input object")


def load_specs(path=CATALOG):
    def invalid_constant(value):
        raise ValueError(f"{path}: non-finite number {value} in JSON (check durationS and call inputs)")

    entries = json.loads(path.read_text(encoding="utf-8"), parse_constant=invalid_constant)
    if not isinstance(entries, list):
        raise ValueError(f"{path}: expected an array of clips")
    specs = {}
    for index, spec in enumerate(entries):
        clip_id = spec.get("id") if isinstance(spec, dict) else None
        if not isinstance(clip_id, str) or not re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", clip_id):
            raise ValueError(f"entry {index}: invalid clip id (use lowercase letters, digits and hyphens)")
        if clip_id in specs:
            raise ValueError(f"duplicate clip id {clip_id!r}")
        for key in ("title", "notes"):
            if not isinstance(spec.get(key), str) or (key == "title" and not spec[key].strip()):
                raise ValueError(f"{clip_id}.{key}: expected a string")
        duration = spec.get("durationS")
        if not finite_number(duration) or (duration != 3 if clip_id == "smoke-menu" else not 4 <= duration <= 8):
            bound = "3" if clip_id == "smoke-menu" else "4–8"
            raise ValueError(f"{clip_id}.durationS: expected {bound} seconds")
        for phase in ("setup", "teardown"):
            if not isinstance(spec.get(phase), list):
                raise ValueError(f"{clip_id}.{phase}: expected an array of calls")
            for i, call in enumerate(spec[phase]):
                validate_call(call, f"{clip_id}.{phase}[{i}]")
        camera = spec.get("camera")
        kind = camera.get("kind") if isinstance(camera, dict) else None
        if kind not in ("static", "orbit", "calls"):
            raise ValueError(f"{clip_id}.camera.kind: expected static, orbit, or calls")
        if kind == "orbit":
            rate = camera.get("updatesPerS")
            if type(rate) is not int or not 1 <= rate <= FPS:
                raise ValueError(f"{clip_id}.camera.updatesPerS: expected an integer from 1 to {FPS}")
            for field in ("fromDeg", "toDeg"):
                if not finite_number(camera.get(field)):
                    raise ValueError(f"{clip_id}.camera.{field}: expected a finite angle")
            validate_call({"tool": camera.get("tool", "SetEditorCamera"), "input": camera.get("input", {})},
                          f"{clip_id}.camera")
        elif kind == "calls":
            if not isinstance(camera.get("calls"), list):
                raise ValueError(f"{clip_id}.camera.calls: expected an array of timed calls")
            for i, call in enumerate(camera["calls"]):
                field = f"{clip_id}.camera.calls[{i}]"
                validate_call(call, field)
                at = call.get("atS")
                if not finite_number(at) or not 0 <= at < duration:
                    raise ValueError(f"{field}.atS: expected an offset in [0, {duration})")
        specs[clip_id] = spec
    return specs


def camera_schedule(spec):
    camera = spec["camera"]
    if camera["kind"] == "static":
        return []
    if camera["kind"] == "calls":
        return sorted(camera["calls"], key=lambda call: call["atS"])
    rate = camera["updatesPerS"]
    count = math.ceil(spec["durationS"] * rate)
    start, end = camera["fromDeg"], camera["toDeg"]
    tool = camera.get("tool", "SetEditorCamera")
    return [
        {"atS": i / rate, "tool": tool,
         "input": {**camera.get("input", {}), "hAngle": start * (1 - t) + end * t}}
        for i in range(count) for t in [i / (count - 1)]
    ]


def bridge_call(port, call):
    command = [sys.executable, BRIDGE, "--port", str(port), call["tool"], json.dumps(call["input"])]
    try:
        process = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, timeout=65)
        response = json.loads(process.stdout)
        if not isinstance(response, dict) or type(response.get("ok")) is not bool:
            raise ValueError("expected a bridge response with a boolean 'ok'")
    except (OSError, subprocess.SubprocessError) as exc:
        return False, str(exc)
    except ValueError as exc:
        return False, process.stderr.strip() or f"invalid bridge response: {exc}"

    data = response.get("data")
    result = data.get("result") if isinstance(data, dict) else None
    output = result.get("output") if isinstance(result, dict) else None
    # The transport can succeed while dispatch or the tool itself reports a failure.
    for layer in (response, result, output):
        if isinstance(layer, dict) and (layer.get("ok") is False or layer.get("success") is False):
            return False, str(layer.get("error") or layer.get("message") or layer.get("code")
                              or process.stderr.strip() or "bridge reported failure")
    if process.returncode:
        return False, process.stderr.strip() or f"bridge CLI exited {process.returncode}"
    return True, ""


def checked_output(command, label, timeout, **kwargs):
    try:
        return subprocess.run(command, check=True, capture_output=True, text=True, timeout=timeout, **kwargs).stdout
    except subprocess.CalledProcessError as exc:
        raise ClipError(f"{label}: {exc.stderr.strip() or f'exit {exc.returncode}'}") from exc
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ClipError(f"{label}: {exc}") from exc


def resolve_window(instance):
    label = f"cannot resolve window for instance {instance}"
    output = checked_output(["bash", str(WINDOW_SCRIPT.expanduser()), "--print-wid", str(instance)], label, 15).strip()
    if not re.fullmatch(r"[0-9]{1,10}", output) or not 0 < int(output) <= 0xffffffff:
        raise ClipError(f"{label}: expected one decimal X window ID, got {output!r}")
    return int(output)


def capture_command(window_id, duration, out):
    return [*FFMPEG, "-f", "x11grab", "-window_id", str(window_id), "-framerate", str(FPS),
            "-draw_mouse", "0", "-t", str(duration), "-i", DISPLAY, "-c:v", "libx264",
            "-preset", "veryfast", "-crf", "18", "-pix_fmt", "yuv420p", "-r", str(FPS),
            "-fps_mode", "cfr", "-t", str(duration), "-movflags", "+faststart", str(out)]


def drive_camera(schedule, start, duration, stop, invoke, warnings):
    for i, call in enumerate(schedule):
        if stop.wait(max(0, start + call["atS"] - time.monotonic())):
            return
        if time.monotonic() >= start + duration:
            warnings.append(f"camera: {len(schedule) - i} scheduled calls missed the capture deadline")
            return
        try:
            error = invoke("camera", call)
        except Exception as exc:
            error = f"camera {call['tool']}: {exc}"
        if error:
            warnings.append(error)
            return


def capture_video(spec, window_id, path, invoke):
    duration = spec["durationS"]
    schedule = camera_schedule(spec)
    stop = threading.Event()
    warnings = []
    driver = None
    with tempfile.TemporaryFile() as stderr:
        start = time.monotonic()
        process = subprocess.Popen(capture_command(window_id, duration, path), stderr=stderr,
                                   env={**os.environ, "DISPLAY": DISPLAY}, start_new_session=True)
        try:
            if schedule:
                driver = threading.Thread(target=drive_camera,
                                          args=(schedule, start, duration, stop, invoke, warnings))
                driver.start()
            try:
                code = process.wait(timeout=duration + 15)
            except subprocess.TimeoutExpired as exc:
                raise ClipError("ffmpeg capture timed out") from exc
            if code:
                stderr.seek(0)
                raise ClipError(f"ffmpeg capture exited {code}: {stderr.read().decode(errors='replace').strip()}")
        finally:
            stop.set()
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
            if driver is not None and driver.ident is not None:
                driver.join()
    return warnings


def probe_video(path):
    output = checked_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-count_frames",
                             "-show_entries", "stream=width,height,r_frame_rate,nb_read_frames,duration",
                             "-of", "json", str(path)], "ffprobe", 60)
    return json.loads(output)


def probe_metrics(probe, expected_duration=None):
    try:
        stream = probe["streams"][0]
        width, height = int(stream["width"]), int(stream["height"])
        fps = float(Fraction(stream["r_frame_rate"]))
        frames = int(stream["nb_read_frames"])
        duration = float(stream["duration"])
        if min(width, height, fps, duration) <= 0 or not finite_number(duration) or frames < 0:
            raise ValueError("invalid video metrics")
    except (KeyError, IndexError, TypeError, ValueError, ZeroDivisionError) as exc:
        raise ClipError(f"ffprobe did not report usable video metrics: {exc}") from exc
    metrics = {"width": width, "height": height, "fps": fps, "nominalFrameRate": stream["r_frame_rate"],
               "decodedFrames": frames, "durationS": duration}
    if expected_duration is not None and frames < expected_duration * FPS * 0.95:
        metrics["warning"] = "short"
    return metrics


def unique_frames(path):
    output = checked_output([*FFMPEG, "-i", str(path), "-map", "0:v:0", "-an", "-vf", "mpdecimate",
                             "-fps_mode", "passthrough", "-progress", "pipe:1", "-f", "null", "-"],
                            "ffmpeg mpdecimate", 60)
    counts = re.findall(r"^frame=\s*(\d+)\s*$", output, re.MULTILINE)
    if not counts or not output.rstrip().endswith("progress=end"):
        raise ClipError("ffmpeg mpdecimate did not report a final frame count")
    return int(counts[-1])


def extract_jpeg(video, seconds, out, *, width=None):
    scale = ["-vf", f"scale={width}:-2"] if width is not None else []
    checked_output([*FFMPEG, "-ss", f"{seconds:.9f}", "-i", str(video), "-map", "0:v:0",
                    *scale, "-frames:v", "1", "-q:v", "2", str(out)], "ffmpeg JPEG extraction", 30)
    if not out.is_file() or not out.stat().st_size:
        raise ClipError(f"ffmpeg produced no frame at {seconds:.3f}s in {video}")


def record(spec, port, instance, out):
    calls = []
    warnings = []

    def invoke(phase, call):
        try:
            ok, error = bridge_call(port, call)
        except Exception as exc:
            ok, error = False, str(exc) or type(exc).__name__
        except KeyboardInterrupt:
            calls.append({**call, "phase": phase, "ok": False, "error": "interrupted"})
            raise
        calls.append({**call, "phase": phase, "ok": ok, "error": error})
        return None if ok else f"{phase} {call['tool']}: {error}"

    out.mkdir(parents=True, exist_ok=True)
    clip_id = spec["id"]
    with tempfile.TemporaryDirectory(prefix=f".{clip_id}-", dir=out) as staging:
        video, poster, sidecar = (Path(staging) / f"{clip_id}.{ext}" for ext in ("mp4", "jpg", "json"))
        try:
            window_id = resolve_window(instance)
            for call in spec["setup"]:
                error = invoke("setup", call)
                if error:
                    raise ClipError(error)
            start = datetime.now(timezone.utc).isoformat()
            warnings.extend(capture_video(spec, window_id, video, invoke) or [])
        finally:
            interrupted = False
            for call in spec["teardown"]:
                try:
                    error = invoke("teardown", call)
                    if error:
                        warnings.append(error)
                        print(f"clip: {error}", file=sys.stderr)
                except KeyboardInterrupt:
                    interrupted = True
            if interrupted:
                raise KeyboardInterrupt

        metrics = probe_metrics(probe_video(video), spec["durationS"])
        unique = unique_frames(video)
        extract_jpeg(video, metrics["durationS"] * 0.4, poster, width=960)
        evidence = {"clipId": clip_id, "startTime": start, "requestedDurationS": spec["durationS"],
                    "windowId": window_id, "port": port, "instance": instance, "bridgeCalls": calls,
                    "uniqueFrames": unique, **metrics}
        short = metrics.get("warning") == "short"
        evidence["warnings"] = [*warnings, *(["short"] if short else [])]
        sidecar.write_text(json.dumps(evidence, indent=2) + "\n", encoding="utf-8")
        for path in (video, poster, sidecar):
            path.replace(out / path.name)
    for warning in warnings:
        if not warning.startswith("teardown "):  # Already surfaced, even if evidence generation failed.
            print(f"clip: {warning}", file=sys.stderr)
    if short:
        print(f"clip: short: decoded {metrics['decodedFrames']} frames; expected {spec['durationS'] * FPS:g}",
              file=sys.stderr)
    print(out / sidecar.name)
    return 3 if short else 1 if warnings else 0


def sample_frames(video, count, out):
    duration = probe_metrics(probe_video(video))["durationS"]
    out.mkdir(parents=True, exist_ok=True)
    for i in range(count):
        # Sample the centre of each bin so no seek lands on EOF.
        path = out / f"frame-{i + 1:02d}.jpg"
        extract_jpeg(video, duration * (i + 0.5) / count, path)
        print(path)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("list", help="list clips in the catalog")
    rec = sub.add_parser("record", help="record one clip and write its MP4, poster, and evidence")
    rec.add_argument("clip_id")
    rec.add_argument("--port", type=int, default=DEFAULT_PORT)
    rec.add_argument("--instance", type=int, default=DEFAULT_INSTANCE)
    rec.add_argument("--out", type=Path, default=Path("clips"))
    rec.add_argument("--dry-run", action="store_true", help="print the plan without touching the game or output")
    frames = sub.add_parser("frames", help="extract evenly spaced JPEGs")
    frames.add_argument("mp4", type=Path)
    frames.add_argument("--n", type=int, default=3)
    frames.add_argument("--out", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        if args.command == "frames":
            if args.n < 1:
                parser.error("--n must be positive")
            sample_frames(args.mp4.resolve(), args.n, args.out.resolve())
        else:
            specs = load_specs()
            if args.command == "list":
                for spec in specs.values():
                    print(f"{spec['id']}\t{spec['title']}")
            else:
                if not 1 <= args.port <= 65535 or args.instance < 0:
                    parser.error("--port must be in 1–65535 and --instance must be non-negative")
                if args.clip_id not in specs:
                    parser.error(f"unknown clip {args.clip_id!r}; run clip.py list")
                spec = specs[args.clip_id]
                out = args.out.resolve()
                if args.dry_run:
                    command = capture_command("<window-id>", spec["durationS"], out / f"{args.clip_id}.mp4")
                    print(json.dumps({**spec, "instance": args.instance, "port": args.port,
                                      "capture": f"DISPLAY={DISPLAY} {shlex.join(command)}",
                                      "schedule": camera_schedule(spec)}, indent=2))
                else:
                    return record(spec, args.port, args.instance, out)
        return 0
    except (ClipError, OSError, ValueError) as exc:
        print(f"clip: {exc}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("clip: interrupted", file=sys.stderr)
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
