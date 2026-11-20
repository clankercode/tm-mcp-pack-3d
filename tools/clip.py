#!/usr/bin/env python3
"""Record a Trackmania window and collect evidence for the demo gallery.

Orbit recipes use fromDeg, toDeg, updatesPerS (integer, 1–60), and an input
object with fixed camera arguments. Each update sets hAngle on tool (default
SetEditorCamera); the last update reaches toDeg before capture ends.
"""

import argparse
from bisect import bisect_left, bisect_right
from datetime import datetime, timezone
import fcntl
from fractions import Fraction
import json
import math
import os
from pathlib import Path
import re
import shlex
import signal
import subprocess
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
from uuid import uuid4


ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "tools" / "clips.json"
BRIDGE = "../tm-control-mcp/tools/call.py"
TMC = Path("~/src/tm-ci-lease/tmc")
WINDOW_SCRIPT = Path("~/.claude-api/skills/running-trackmania-on-x-boss/scripts/capture-instance-window.sh")
DISPLAY = ":0"  # the desktop; a lease on a nested KWin/Xwayland uses its own display (instance_display)
FPS = 60
DEFAULT_PORT = 30500
DEFAULT_INSTANCE = 5
LOCK_DIR = Path("/tmp")
FFMPEG = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-y"]


class ClipError(Exception):
    pass


class CameraCallTimeout(ClipError):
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


def bridge_command(port, route):
    return [sys.executable, BRIDGE, "--port", str(port), route]


def camera_subprocess(command, stop, timeout, on_spawn):
    if stop.is_set():
        raise ClipError("camera call cancelled")
    with subprocess.Popen(command, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          text=True, errors="replace", start_new_session=True) as child:
        on_spawn()
        # Closing the client does not cancel the game's coroutine. Once sent,
        # wait for a reply even if capture is over, subject to the call timeout.
        try:
            stdout, stderr = child.communicate(timeout=timeout)
        except subprocess.TimeoutExpired as exc:
            child.kill()
            child.wait()
            raise CameraCallTimeout(f"camera call timed out after {timeout:g}s") from exc
        return subprocess.CompletedProcess(command, child.returncode, stdout, stderr)


def bridge_call(port, call, *, stop=None, timeout=5, on_spawn=lambda: None):
    command = [*bridge_command(port, call["tool"]), json.dumps(call["input"])]
    try:
        if stop is None:
            # Keep terminal Ctrl-C in the recorder; an in-flight setup or
            # teardown call must be allowed to finish before proceeding.
            process = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, timeout=65,
                                     start_new_session=True)
        else:
            command.extend(["--timeout", str(timeout + 1)])
            process = camera_subprocess(command, stop, timeout, on_spawn)
    except CameraCallTimeout:
        raise
    except (ClipError, OSError, subprocess.SubprocessError) as exc:
        return False, str(exc)
    try:
        response = json.loads(process.stdout)
        if not isinstance(response, dict) or type(response.get("ok")) is not bool:
            raise ValueError("expected a bridge response with a boolean 'ok'")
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


def verify_identity(port, instance):
    label = f"cannot verify identity for instance {instance} on port {port}"
    try:
        status = json.loads(checked_output(bridge_command(port, "status"), label, 8, cwd=ROOT))
        sock = status["data"]["socket"]
        if status.get("ok") is not True or sock.get("state") != "listening" or sock.get("boundPort") != port:
            raise ClipError(f"{label}: bridge did not report listening on {port} (boundPort={sock.get('boundPort')!r})")
        status = json.loads(checked_output([sys.executable, str(TMC.expanduser()), "status", "-i",
                                           str(instance), "--json"], label, 15))
        game = status["instances"][str(instance)]
        game_pids, wine_pids = game["game_pids"], game["wineserver_pids"]
        if (not isinstance(game_pids, list) or len(game_pids) != 1 or not isinstance(wine_pids, list)
                or not all(type(pid) is int and pid > 0 for pid in game_pids + wine_pids)):
            raise ClipError(f"{label}: tmc did not identify a unique live game and its process set")
    except (AttributeError, KeyError, TypeError, ValueError) as exc:
        raise ClipError(f"{label}: unusable bridge or tmc status: {exc}") from exc

    # tmc supplies the instance's process identities. Check the actual listener
    # owner, not just the wanted/override port, which could belong to another game.
    listeners = checked_output(["ss", "-H", "-ltnp", f"sport = :{port}"], label, 5)
    pids = set()
    for line in listeners.splitlines():
        fields = line.split()
        if len(fields) < 5 or fields[3].rsplit(":", 1)[0] not in ("127.0.0.1", "0.0.0.0", "*", "[::]", "[::ffff:127.0.0.1]"):
            continue
        owners = {int(pid) for pid in re.findall(r"\bpid=(\d+)", line)}
        if not owners:
            raise ClipError(f"{label}: listener owner is not visible")
        pids.update(owners)
    if not pids or not pids.issubset(game_pids + wine_pids):
        raise ClipError(f"{label}: listener PIDs {sorted(pids)} do not match tmc game/Wine PIDs {game_pids + wine_pids}")
    return {"checked": True, "boundPort": sock["boundPort"], "portOverride": sock.get("portOverride"),
            "wantedPort": 30000 + instance * 100, "gamePids": game_pids,
            "wineserverPids": wine_pids, "listenerPids": sorted(pids)}


def resolve_window(instance):
    label = f"cannot resolve window for instance {instance}"
    output = checked_output(["bash", str(WINDOW_SCRIPT.expanduser()), "--print-wid", str(instance)], label, 15).strip()
    if not re.fullmatch(r"[0-9]{1,10}", output) or not 0 < int(output) <= 0xffffffff:
        raise ClipError(f"{label}: expected one decimal X window ID, got {output!r}")
    return int(output)


def instance_display(game_pids):
    """The X display of the instance's game (tmc instance_x_env): the DISPLAY in the game process's environment
    when it is a live non-desktop display (a lease's nested :100+N, no cookie), else the desktop DISPLAY. The game
    pid comes from verify_identity (tmc); no subprocess is spawned here."""
    for pid in game_pids or ():
        try:
            env = Path(f"/proc/{int(pid)}/environ").read_bytes().split(b"\0")
        except (OSError, TypeError, ValueError):
            continue
        for kv in env:
            if kv.startswith(b"DISPLAY="):
                d = kv[8:].decode(errors="replace")
                num = d[1:].split(".")[0] if d.startswith(":") else ""
                if num.isdigit() and d != DISPLAY and Path(f"/tmp/.X11-unix/X{num}").exists():
                    return f":{num}"
    return DISPLAY


def capture_env(display):
    env = {**os.environ, "DISPLAY": display}
    if display != DISPLAY:
        env.pop("XAUTHORITY", None)  # a nested Xwayland started without auth
    return env


def capture_command(window_id, duration, out, display=DISPLAY):
    return [*FFMPEG, "-f", "x11grab", "-window_id", str(window_id), "-framerate", str(FPS),
            "-draw_mouse", "0", "-t", str(duration), "-i", display, "-c:v", "libx264",
            "-preset", "veryfast", "-crf", "18", "-pix_fmt", "yuv420p", "-r", str(FPS),
            "-fps_mode", "cfr", "-t", str(duration), "-movflags", "+faststart", str(out)]


def drive_camera(schedule, start, duration, stop, invoke, warnings, stats):
    def spawned():
        stats["issued"] += 1
        stats["skipped"] -= 1

    offsets = [call["atS"] for call in schedule]
    i = 0
    while i < len(schedule):
        if stop.wait(max(0, start + offsets[i] - time.monotonic())):
            return
        elapsed = time.monotonic() - start
        if elapsed >= duration:
            return
        # For irregular schedules the interval ends at the next distinct time.
        # Preserve the order of multiple calls deliberately due at the same time.
        next_time = bisect_right(offsets, offsets[i], lo=i + 1)
        if next_time < len(schedule) and elapsed > offsets[next_time]:
            newest = bisect_right(offsets, elapsed, lo=next_time) - 1
            i = bisect_left(offsets, offsets[newest], lo=next_time, hi=newest)
        call = schedule[i]
        issued_before = stats["issued"]
        try:
            error = invoke("camera", call, stop, spawned)
        except CameraCallTimeout:
            warnings.append("camera_call_timeout")
            return
        if error:
            if not stop.is_set() or stats["issued"] > issued_before:
                warnings.append(error)
            return
        stats["ok"] += 1
        i += 1


def capture_video(spec, window_id, path, invoke, state, settle_s):
    duration = spec["durationS"]
    display = getattr(state, "display", DISPLAY)  # set by record_clip from the instance (instance_display)
    schedule = camera_schedule(spec)
    stop = threading.Event()
    warnings = state.camera_warnings
    stats = state.camera_stats
    process = driver = None

    with tempfile.TemporaryFile() as stderr:
        try:
            start = time.monotonic()
            deadline = start + duration + 15
            if not state.interrupted:
                process = subprocess.Popen(capture_command(window_id, duration, path, display), stderr=stderr,
                                           env=capture_env(display), start_new_session=True)
            if schedule and not state.interrupted:
                driver = threading.Thread(target=drive_camera,
                                          args=(schedule, start, duration, stop, invoke, warnings, stats))
                driver.start()
            while not state.interrupted:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise ClipError("ffmpeg capture timed out")
                try:
                    code = process.wait(timeout=min(remaining, 0.05))
                except subprocess.TimeoutExpired:
                    continue
                if code and not state.interrupted:
                    stderr.seek(0)
                    raise ClipError(f"ffmpeg capture exited {code}: {stderr.read().decode(errors='replace').strip()}")
                break
        finally:
            stop.set()
            try:
                if process is not None and process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()
            finally:
                if driver is not None and driver.ident is not None:
                    driver.join()
                if "camera_call_timeout" in warnings:
                    print(f"clip: camera_call_timeout: waiting {settle_s:g}s before teardown; "
                          "the game-side call may still be running", file=sys.stderr)
                    time.sleep(settle_s)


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
    out.unlink(missing_ok=True)
    scale = ["-vf", f"scale={width}:-2"] if width is not None else []
    checked_output([*FFMPEG, "-ss", f"{seconds:.9f}", "-i", str(video), "-map", "0:v:0",
                    *scale, "-frames:v", "1", "-q:v", "2", str(out)], "ffmpeg JPEG extraction", 30)
    if not out.is_file() or not out.stat().st_size:
        raise ClipError(f"ffmpeg produced no frame at {seconds:.3f}s in {video}")


def record(spec, port, instance, out, *, identity_check=True, camera_timeout=5, settle_s=2):
    lock_path = LOCK_DIR / f"d3clip-instance-{instance}.lock"
    fd = os.open(lock_path, os.O_RDONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print(f"clip: another clip.py record is running for instance {instance}", file=sys.stderr)
            return 4
        return record_locked(spec, port, instance, out, identity_check, camera_timeout, settle_s)
    finally:
        # Keep the inode at this path so future contenders use the same lock.
        os.close(fd)


def record_locked(spec, port, instance, out, identity_check, camera_timeout, settle_s):
    scheduled = len(camera_schedule(spec))
    state = SimpleNamespace(interrupted=False, publishing=False, camera_warnings=[],
                            camera_stats=dict(scheduled=scheduled, issued=0, ok=0, skipped=scheduled))

    def interrupt(*_):
        if not state.publishing:
            state.interrupted = True

    previous = signal.signal(signal.SIGINT, interrupt)
    try:
        try:
            result = record_clip(spec, port, instance, out, identity_check, camera_timeout, settle_s, state)
        except (ClipError, OSError, ValueError):
            if not state.interrupted:
                raise
            result = 130
        if state.interrupted:
            print("clip: interrupted", file=sys.stderr)
    finally:
        signal.signal(signal.SIGINT, previous)
    return 130 if state.interrupted else result


def publish_clip(video, poster, sidecar, final_video, final_poster, final_sidecar):
    # Each rename is atomic, but the set is not. Keep the old media until
    # the sidecar is in place so a failed rename can roll back earlier ones.
    with tempfile.TemporaryDirectory(prefix=f".{final_video.stem}-", dir=final_video.parent) as staging:
        backups = {}
        for path in (final_video, final_poster):
            backup = Path(staging) / path.name
            try:
                os.link(path, backup, follow_symlinks=False)
            except FileNotFoundError:
                continue
            backups[path] = backup
        changed = []
        try:
            os.replace(video, final_video)
            changed.append(final_video)
            if poster is None:
                final_poster.unlink(missing_ok=True)
            else:
                os.replace(poster, final_poster)
            changed.append(final_poster)
            os.replace(sidecar, final_sidecar)
        except OSError:
            for path in reversed(changed):
                if path in backups:
                    os.replace(backups[path], path)
                else:
                    path.unlink(missing_ok=True)
            raise


def record_clip(spec, port, instance, out, identity_check, camera_timeout, settle_s, state):
    calls = []
    warnings = []

    def invoke(phase, call, stop=None, on_spawn=None):
        try:
            if stop is None:
                ok, error = bridge_call(port, call)
            else:
                ok, error = bridge_call(port, call, stop=stop, timeout=camera_timeout, on_spawn=on_spawn)
        except CameraCallTimeout as exc:
            calls.append({**call, "phase": phase, "ok": False, "error": str(exc)})
            raise
        except Exception as exc:
            ok, error = False, str(exc) or type(exc).__name__
        calls.append({**call, "phase": phase, "ok": ok, "error": error})
        return None if ok else f"{phase} {call['tool']}: {error}"

    out.mkdir(parents=True, exist_ok=True)
    clip_id = spec["id"]
    staging = f"{clip_id}.partial-{uuid4().hex}"
    video, poster, sidecar = (out / f"{staging}.{ext}" for ext in ("mp4", "jpg", "json"))
    final_video, final_poster, final_sidecar = (out / f"{clip_id}.{ext}" for ext in ("mp4", "jpg", "json"))
    camera_stats = state.camera_stats
    evidence = {"clipId": clip_id, "startTime": None, "requestedDurationS": spec["durationS"],
                "windowId": None, "port": port, "instance": instance, "identity": {"checked": False},
                "bridgeCalls": calls, "cameraCalls": camera_stats, "warnings": warnings}

    def write_sidecar():
        sidecar.write_text(json.dumps(evidence, indent=2) + "\n", encoding="utf-8")

    def publish_failure():
        if state.interrupted:
            evidence["interrupted"] = True
        evidence["mediaPublished"] = False
        write_sidecar()
        failed_sidecar = out / f"{clip_id}.failed.json"
        os.replace(sidecar, failed_sidecar)
        print(failed_sidecar)

    try:
        # Do not dispatch even teardown on an unverified endpoint.
        if identity_check:
            evidence["identity"] = verify_identity(port, instance)
        if not state.interrupted:
            try:
                evidence["windowId"] = resolve_window(instance)
                evidence["display"] = state.display = instance_display(evidence["identity"].get("gamePids"))
                for call in spec["setup"]:
                    if state.interrupted:
                        break
                    error = invoke("setup", call)
                    if error:
                        raise ClipError(error)
                if not state.interrupted:
                    evidence["startTime"] = datetime.now(timezone.utc).isoformat()
                    capture_video(spec, evidence["windowId"], video, invoke, state, settle_s)
            finally:
                warnings.extend(state.camera_warnings)
                if "camera_call_timeout" in state.camera_warnings:
                    evidence["teardownRisk"] = {
                        "settleDelayS": settle_s,
                        "note": "Teardown may race a still-running game-side camera call.",
                    }
                for call in spec["teardown"]:
                    error = invoke("teardown", call)
                    if error:
                        warnings.append(error)
                        print(f"clip: {error}", file=sys.stderr)

        if state.interrupted:
            publish_failure()
            return 130

        metrics = probe_metrics(probe_video(video), spec["durationS"])
        evidence.update(metrics)
        if not state.interrupted:
            evidence["uniqueFrames"] = unique_frames(video) if metrics["decodedFrames"] else 0

        short = metrics.get("warning") == "short"
        lag = camera_stats["issued"] * 10 < camera_stats["scheduled"] * 9
        exit_code = 3 if short or lag else 1 if warnings else 0
        if short:
            warnings.append("short")
        if lag:
            evidence.setdefault("warning", "camera_lag")
            warnings.append("camera_lag")

        for warning in state.camera_warnings:
            if warning != "camera_call_timeout":  # Already printed before the settle delay.
                print(f"clip: {warning}", file=sys.stderr)
        if short:
            print(f"clip: short: decoded {metrics['decodedFrames']} frames; expected {spec['durationS'] * FPS:g}",
                  file=sys.stderr)
        if lag:
            print(f"clip: camera_lag: issued {camera_stats['issued']} of {camera_stats['scheduled']} scheduled calls",
                  file=sys.stderr)
        if state.interrupted or exit_code == 1:
            publish_failure()
            return exit_code

        # Stage evidence before trying the poster, but publish it last.
        write_sidecar()
        last_frame = max(0, metrics["decodedFrames"] - 1) / metrics["fps"]
        seek = min(metrics["durationS"] * 0.4, last_frame)
        poster_ready = False
        try:
            try:
                extract_jpeg(video, seek, poster, width=960)
            except (ClipError, OSError):
                if seek == 0 or state.interrupted:
                    raise
                extract_jpeg(video, 0, poster, width=960)
            poster_ready = True
        except (ClipError, OSError) as exc:
            warnings.append("poster_failed")
            write_sidecar()
            print(f"clip: poster_failed: {exc}", file=sys.stderr)

        # Finish the short publish step once begun, rather than report an
        # interrupted run after any final name has already been replaced.
        state.publishing = True
        if state.interrupted:
            publish_failure()
            return 130
        publish_clip(video, poster if poster_ready else None, sidecar,
                     final_video, final_poster, final_sidecar)
    except Exception as exc:
        warnings.append(str(exc) or type(exc).__name__)
        publish_failure()
        raise
    finally:
        for partial in (video, poster, sidecar):
            partial.unlink(missing_ok=True)
    print(final_sidecar)
    return exit_code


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
    rec.add_argument("--camera-timeout", type=float, default=5, help="camera call timeout in seconds (default: 5)")
    rec.add_argument("--settle-s", type=float, default=2, help="delay after a camera call timeout (default: 2s)")
    rec.add_argument("--no-identity-check", action="store_true", help=argparse.SUPPRESS)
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
                if not finite_number(args.camera_timeout) or args.camera_timeout <= 0:
                    parser.error("--camera-timeout must be a positive finite number")
                if not finite_number(args.settle_s) or args.settle_s < 0:
                    parser.error("--settle-s must be a non-negative finite number")
                if args.clip_id not in specs:
                    parser.error(f"unknown clip {args.clip_id!r}; run clip.py list")
                spec = specs[args.clip_id]
                out = args.out.resolve()
                if args.dry_run:
                    command = capture_command("<window-id>", spec["durationS"], out / f"{args.clip_id}.mp4")
                    print(json.dumps({**spec, "instance": args.instance, "port": args.port,
                                      "capture": f"DISPLAY=<instance display, else {DISPLAY}> {shlex.join(command)}",
                                      "schedule": camera_schedule(spec)}, indent=2))
                else:
                    return record(spec, args.port, args.instance, out,
                                  identity_check=not args.no_identity_check, camera_timeout=args.camera_timeout,
                                  settle_s=args.settle_s)
        return 0
    except (ClipError, OSError, ValueError) as exc:
        print(f"clip: {exc}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("clip: interrupted", file=sys.stderr)
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
