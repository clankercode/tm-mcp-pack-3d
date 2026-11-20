import fcntl
import importlib
import json
import signal
import subprocess
import sys
import threading

import pytest


@pytest.fixture
def clip(monkeypatch, tmp_path_factory):
    module = importlib.import_module("clip")
    monkeypatch.setattr(module, "LOCK_DIR", tmp_path_factory.mktemp("clip-locks"))
    return module


def recipe(**overrides):
    return dict(id="test-clip", title="Test clip", notes="", durationS=4,
                setup=[], camera={"kind": "static"}, teardown=[]) | overrides


def call(tool, **inputs):
    return {"tool": tool, "input": inputs}


def test_catalog_includes_smoke_and_fourteen_placeholders(clip):
    specs = clip.load_specs()
    smoke = specs.pop("smoke-menu")
    assert (smoke["durationS"], smoke["setup"], smoke["camera"]) == (3, [], {"kind": "static"})
    assert len(specs) == 14
    assert all(spec["todo"] is True and spec["setup"] for spec in specs.values())


@pytest.mark.parametrize(("changes", "field"), [
    ({"durationS": duration}, "durationS") for duration in [3, 8.01, True, "4", float("nan")]
] + [
    ({"camera": {"kind": "pan"}}, "camera.kind"),
    ({"camera": {"kind": "calls", "calls": [{"atS": 4, **call("Late")}]}}, "atS"),
    ({"id": "../test-clip"}, "id"),
])
def test_invalid_spec_is_rejected(clip, tmp_path, changes, field):
    path = tmp_path / "clips.json"
    path.write_text(json.dumps([recipe(**changes)]))
    with pytest.raises(ValueError, match=field):
        clip.load_specs(path)


def test_orbit_sweeps_endpoints_while_recording(clip):
    schedule = clip.camera_schedule(recipe(camera={
        "kind": "orbit", "updatesPerS": 2, "fromDeg": -30, "toDeg": 60,
        "input": {"x": 12, "distance": 40, "animate": False},
    }))
    assert [move["atS"] for move in schedule] == [0, .5, 1, 1.5, 2, 2.5, 3, 3.5]
    assert schedule[0] == {"atS": 0, **call("SetEditorCamera", x=12, distance=40, animate=False, hAngle=-30)}
    assert schedule[-1]["input"]["hAngle"] == 60


def test_timed_calls_are_sorted(clip):
    early = {"atS": 0, **call("Early")}
    late = {"atS": 2, **call("Late")}
    assert clip.camera_schedule(recipe(camera={"kind": "calls", "calls": [late, early]})) == [early, late]


def test_ffmpeg_targets_only_the_resolved_window_at_60_fps(clip, tmp_path):
    command = clip.capture_command(12345, 4, tmp_path / "out.mp4")
    for flag, value in {"-f": "x11grab", "-framerate": "60", "-window_id": "12345",
                        "-draw_mouse": "0", "-movflags": "+faststart", "-i": ":0"}.items():
        assert command[command.index(flag) + 1] == value


def test_capture_caps_output_duration_after_cfr_conversion(clip, tmp_path):
    command = clip.capture_command(12345, 3, tmp_path / "out.mp4")
    output_args = command[command.index("-i") + 2:]
    assert output_args[output_args.index("-t") + 1] == "3"


@pytest.mark.parametrize(("decoded", "short"), [(227, True), (228, False)])
def test_short_detection_uses_decoded_frames(clip, decoded, short):
    fake_probe = {"streams": [{"width": 1920, "height": 1080, "r_frame_rate": "60/1",
                               "duration": "4.000000", "nb_read_frames": str(decoded), "nb_frames": "240"}]}
    assert (clip.probe_metrics(fake_probe, 4).get("warning") == "short") is short


def test_bridge_reports_tool_failure_even_if_transport_succeeded(clip, monkeypatch):
    response = {"ok": True, "error": "", "data": {"result": {"success": False,
                "error": "No map editor is active", "output": None}}}
    monkeypatch.setattr(clip.subprocess, "run", lambda *a, **kw: subprocess.CompletedProcess(
        a[0], 0, json.dumps(response), ""))
    assert clip.bridge_call(30500, call("SetEditorCamera")) == (False, "No map editor is active")


@pytest.mark.parametrize("failure", [RuntimeError("capture broke")])
def test_record_runs_teardown_on_capture_exception(clip, tmp_path, monkeypatch, failure):
    seen = []

    def bridge(port, entry):
        seen.append((port, entry["tool"]))
        return True, ""

    def capture(*args):
        raise failure

    monkeypatch.setattr(clip, "bridge_call", bridge)
    monkeypatch.setattr(clip, "resolve_window", lambda _: 12345)
    monkeypatch.setattr(clip, "capture_video", capture)
    spec = recipe(setup=[call("Open")], teardown=[call("Close")])
    with pytest.raises(type(failure)):
        clip.record(spec, 30500, 5, tmp_path, identity_check=False)
    assert seen == [(30500, "Open"), (30500, "Close")]
    failed = tmp_path / "test-clip.failed.json"
    assert list(tmp_path.iterdir()) == [failed]
    evidence = json.loads(failed.read_text())
    assert evidence["mediaPublished"] is False
    assert "capture broke" in evidence["warnings"]


def test_setup_rejection_skips_capture_but_runs_all_teardown(clip, tmp_path, monkeypatch):
    seen = []

    def bridge(port, entry):
        seen.append(entry["tool"])
        return (True, "") if entry["tool"] == "Restore" else (False, "not in editor")

    monkeypatch.setattr(clip, "bridge_call", bridge)
    monkeypatch.setattr(clip, "resolve_window", lambda _: 12345)
    monkeypatch.setattr(clip, "capture_video", lambda *a: pytest.fail("must not start recording"))
    spec = recipe(setup=[call("Open"), call("NotReached")], teardown=[call("Close"), call("Restore")])
    with pytest.raises(clip.ClipError, match="setup Open: not in editor"):
        clip.record(spec, 30500, 5, tmp_path, identity_check=False)
    assert seen == ["Open", "Close", "Restore"]


def test_record_publishes_short_sidecar_and_exits_three(clip, tmp_path, monkeypatch):
    fake_probe = {"streams": [{"width": 1920, "height": 1080, "r_frame_rate": "60/1",
                               "duration": "3.5", "nb_read_frames": "210"}]}
    monkeypatch.setattr(clip, "resolve_window", lambda instance: 12345)
    monkeypatch.setattr(clip, "bridge_call", lambda *_: (True, ""))

    def capture(spec, wid, path, invoke, state, settle_s):
        path.write_bytes(b"mp4")

    monkeypatch.setattr(clip, "capture_video", capture)
    monkeypatch.setattr(clip, "probe_video", lambda *_: fake_probe)
    monkeypatch.setattr(clip, "unique_frames", lambda *_: 95)

    def jpeg(video, seconds, out, *, width=None):
        assert seconds == pytest.approx(1.4)
        assert width == 960
        out.write_bytes(b"jpeg")

    monkeypatch.setattr(clip, "extract_jpeg", jpeg)
    monkeypatch.setattr(clip, "load_specs", lambda: {"test-clip": recipe(
        setup=[call("Open")], teardown=[call("Close")])})
    assert clip.main(["record", "test-clip", "--no-identity-check", "--out", str(tmp_path)]) == 3
    assert sorted(path.suffix for path in tmp_path.iterdir()) == [".jpg", ".json", ".mp4"]
    sidecar = json.loads((tmp_path / "test-clip.json").read_text())
    assert sidecar["warning"] == "short"
    assert (sidecar["clipId"], sidecar["port"], sidecar["windowId"]) == ("test-clip", 30500, 12345)
    assert (sidecar["width"], sidecar["height"], sidecar["fps"]) == (1920, 1080, 60)
    assert (sidecar["decodedFrames"], sidecar["uniqueFrames"]) == (210, 95)
    assert [(c["phase"], c["tool"], c["ok"], c["error"]) for c in sidecar["bridgeCalls"]] == [
        ("setup", "Open", True, ""), ("teardown", "Close", True, ""),
    ]


def test_dry_run_does_not_need_game_or_create_output(clip, tmp_path, monkeypatch, capsys):
    out = tmp_path / "not-created"
    monkeypatch.setattr(clip, "resolve_window", lambda *_: pytest.fail("resolved a live window"))
    assert clip.main(["record", "smoke-menu", "--dry-run", "--out", str(out)]) == 0
    assert json.loads(capsys.readouterr().out)["id"] == "smoke-menu"
    assert not out.exists()
    assert not list(clip.LOCK_DIR.iterdir())


def test_busy_instance_rejects_record_without_touching_first_run(clip, tmp_path, monkeypatch, capsys):
    partials = {tmp_path / f"smoke-menu.partial-first.{ext}": ext.encode()
                for ext in ("mp4", "jpg", "json")}
    for path, data in partials.items():
        path.write_bytes(data)
    monkeypatch.setattr(clip, "verify_identity", lambda *_: pytest.fail("ran preflight while locked"))
    with (clip.LOCK_DIR / "d3clip-instance-5.lock").open("wb") as first:
        first.write(b"first owner")
        first.flush()
        fcntl.flock(first, fcntl.LOCK_EX | fcntl.LOCK_NB)
        assert clip.main(["record", "smoke-menu", "--out", str(tmp_path)]) == 4
    assert "another clip.py record is running for instance 5" in capsys.readouterr().err
    assert {path: path.read_bytes() for path in tmp_path.iterdir()} == partials
    assert (clip.LOCK_DIR / "d3clip-instance-5.lock").read_bytes() == b"first owner"


@pytest.mark.parametrize("fail", [False, True])
def test_record_holds_instance_lock_until_cleanup(clip, tmp_path, monkeypatch, fail):
    fake_record_outputs(clip, monkeypatch)
    lock_path = clip.LOCK_DIR / "d3clip-instance-5.lock"

    def identity(*_):
        with lock_path.open("rb") as contender, pytest.raises(BlockingIOError):
            fcntl.flock(contender, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if fail:
            raise clip.ClipError("preflight failed")
        return {"checked": True}

    monkeypatch.setattr(clip, "verify_identity", identity)
    original_replace = clip.os.replace

    def replace(source, dest):
        with lock_path.open("rb") as contender, pytest.raises(BlockingIOError):
            fcntl.flock(contender, fcntl.LOCK_EX | fcntl.LOCK_NB)
        original_replace(source, dest)

    monkeypatch.setattr(clip.os, "replace", replace)
    if fail:
        with pytest.raises(clip.ClipError, match="preflight failed"):
            clip.record(recipe(), 30500, 5, tmp_path)
    else:
        assert clip.record(recipe(), 30500, 5, tmp_path) == 0
    with lock_path.open("rb") as contender:
        fcntl.flock(contender, fcntl.LOCK_EX | fcntl.LOCK_NB)


@pytest.mark.parametrize("during", ["setup", "teardown"])
def test_sigint_preserves_teardown_and_restores_handler(clip, tmp_path, monkeypatch, capsys, during):
    events = []
    old_handler = signal.getsignal(signal.SIGINT)

    def bridge(port, entry):
        tool = entry["tool"]
        if tool == ("Open" if during == "setup" else "Close"):
            signal.raise_signal(signal.SIGINT)
            signal.raise_signal(signal.SIGINT)
        events.append(tool)
        return True, ""

    fake_record_outputs(clip, monkeypatch)
    monkeypatch.setattr(clip, "bridge_call", bridge)
    if during == "setup":
        monkeypatch.setattr(clip, "capture_video", lambda *a: pytest.fail("captured after SIGINT"))
    spec = recipe(setup=[call("Open"), call("Next")], teardown=[call("Close"), call("Restore")])
    assert clip.record(spec, 30500, 5, tmp_path, identity_check=False) == 130
    assert events == (["Open", "Close", "Restore"] if during == "setup" else
                      ["Open", "Next", "Close", "Restore"])
    assert signal.getsignal(signal.SIGINT) == old_handler
    assert capsys.readouterr().err.count("clip: interrupted") == 1


def test_camera_cancelled_before_spawn_counts_as_skipped(clip, monkeypatch):
    stop = threading.Event()
    monkeypatch.setattr(clip.subprocess, "Popen", lambda *a, **kw: pytest.fail("spawned after stop"))

    def invoke(phase, entry, stop, on_spawn):
        stop.set()  # Stop after the scheduler selected a call, but before spawn.
        ok, error = clip.bridge_call(30500, entry, stop=stop, on_spawn=on_spawn)
        return None if ok else error

    stats = dict(scheduled=1, issued=0, ok=0, skipped=1)
    clip.drive_camera([{"atS": 0, **call("Camera")}], clip.time.monotonic(), 4, stop, invoke, [], stats)
    assert stats == dict(scheduled=1, issued=0, ok=0, skipped=1)


def test_camera_bridge_finishes_current_call_after_stop(clip, monkeypatch):
    started = threading.Event()
    complete = threading.Event()
    stop = threading.Event()
    killed = []

    class Child:
        returncode = None

        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

        def communicate(self, timeout):
            started.set()
            if not complete.wait(timeout):
                raise subprocess.TimeoutExpired("camera", timeout)
            self.returncode = 0
            return json.dumps({"ok": True, "data": {"result": {"output": {}}}}), ""

        def kill(self):
            killed.append(True)
            self.returncode = -signal.SIGKILL
            complete.set()

        def poll(self):
            return self.returncode

        def wait(self):
            return self.returncode

    monkeypatch.setattr(clip.subprocess, "Popen", lambda *a, **kw: Child())
    replies = []
    worker = threading.Thread(target=lambda: replies.append(clip.bridge_call(
        30500, call("Camera"), stop=stop, timeout=1)))
    worker.start()
    try:
        assert started.wait(0.5)
        stop.set()
        worker.join(0.12)
        assert worker.is_alive()
        assert not killed
        complete.set()
        worker.join(0.5)
        assert not worker.is_alive()
        assert replies == [(True, "")]
    finally:
        complete.set()
        worker.join(2)


def test_camera_call_timeout_reaps_child(clip, monkeypatch):
    real_popen = subprocess.Popen
    children = []

    def start(command, **kwargs):
        child = real_popen([sys.executable, "-c", "import time; time.sleep(60)"], **kwargs)
        children.append(child)
        return child

    monkeypatch.setattr(clip.subprocess, "Popen", start)
    try:
        with pytest.raises(clip.CameraCallTimeout, match="timed out after 0.1s"):
            clip.bridge_call(30500, call("Camera"), stop=threading.Event(), timeout=0.1)
        assert children[0].returncode == -signal.SIGKILL
    finally:
        for child in children:
            if child.poll() is None:
                child.kill()
                child.wait()


@pytest.mark.parametrize(("encoder_exit", "interrupt"), [(0, False), (0, True), (7, False), (7, True)])
def test_capture_settles_after_camera_timeout_before_teardown(
        clip, monkeypatch, tmp_path, encoder_exit, interrupt):
    child_started = threading.Event()
    real_popen = subprocess.Popen
    children = []

    class Encoder:
        returncode = None

        def wait(self, timeout):
            assert child_started.wait(2)
            if interrupt and not encoder_exit and self.returncode is None:
                signal.raise_signal(signal.SIGINT)
                raise subprocess.TimeoutExpired("ffmpeg", timeout)
            self.returncode = self.returncode or encoder_exit
            return self.returncode

        def poll(self):
            return self.returncode

        def terminate(self):
            self.returncode = -signal.SIGTERM

    def start(command, **kwargs):
        if command[0] == "ffmpeg":
            return Encoder()
        child = real_popen([sys.executable, "-c", "import time; time.sleep(60)"], **kwargs)
        children.append(child)
        child_started.set()
        return child

    bridge = clip.bridge_call
    events = []

    def call_bridge(port, entry, **kwargs):
        if entry["tool"] == "Close":
            events.append(("teardown", children[0].returncode))
            return True, ""
        return bridge(port, entry, **kwargs)

    monkeypatch.setattr(clip.subprocess, "Popen", start)
    monkeypatch.setattr(clip, "bridge_call", call_bridge)

    def settle(duration):
        events.append(("settle", duration))
        if interrupt and encoder_exit:
            signal.raise_signal(signal.SIGINT)

    monkeypatch.setattr(clip.time, "sleep", settle)
    spec = recipe(camera={"kind": "calls", "calls": [{"atS": 0, **call("Camera")}]},
                  teardown=[call("Close")])
    capture = clip.capture_video
    fake_record_outputs(clip, monkeypatch)

    def encode(spec, wid, path, *args):
        path.write_bytes(b"mp4")
        return capture(spec, wid, path, *args)

    monkeypatch.setattr(clip, "capture_video", encode)
    if encoder_exit and not interrupt:
        with pytest.raises(clip.ClipError, match="ffmpeg capture exited 7"):
            clip.record(spec, 30500, 5, tmp_path, identity_check=False,
                        camera_timeout=0.15, settle_s=1.25)
    else:
        assert clip.record(spec, 30500, 5, tmp_path, identity_check=False,
                           camera_timeout=0.15, settle_s=1.25) == (130 if interrupt else 1)
    assert events == [("settle", 1.25), ("teardown", -signal.SIGKILL)]
    evidence = json.loads((tmp_path / "test-clip.failed.json").read_text())
    if interrupt:
        assert evidence["interrupted"] is True
    assert "camera_call_timeout" in evidence["warnings"]
    if encoder_exit:
        assert any("ffmpeg capture exited 7" in warning for warning in evidence["warnings"])
    assert evidence["teardownRisk"]["settleDelayS"] == 1.25
    assert "may race" in evidence["teardownRisk"]["note"]
    assert evidence["cameraCalls"] == dict(scheduled=1, issued=1, ok=0, skipped=0)


def test_overdue_camera_moves_skip_to_newest_due(clip, monkeypatch):
    now = [50.0]
    monkeypatch.setattr(clip.time, "monotonic", lambda: now[0])
    sent = []
    schedule = [{"atS": i / 2, **call("Camera", index=i)} for i in range(8)]

    def invoke(phase, entry, stop, on_spawn):
        on_spawn()
        i = entry["input"]["index"]
        sent.append(i)
        now[0] += 1.6 if i == 0 else 0.5

    def wait(delay):
        now[0] += delay
        return False

    stop = threading.Event()
    monkeypatch.setattr(stop, "wait", wait)
    stats = dict(scheduled=8, issued=0, ok=0, skipped=8)
    clip.drive_camera(schedule, 50, 4, stop, invoke, [], stats)
    assert sent == [0, 3, 4, 5, 6, 7]
    assert stats == dict(scheduled=8, issued=6, ok=6, skipped=2)


def fake_record_outputs(clip, monkeypatch, *, count=240, duration=4, camera_stats=None):
    def capture(spec, wid, path, invoke, state, settle_s):
        path.write_bytes(b"mp4")
        if camera_stats is not None:
            state.camera_stats.update(camera_stats)

    monkeypatch.setattr(clip, "resolve_window", lambda _: 12345)
    monkeypatch.setattr(clip, "capture_video", capture)
    monkeypatch.setattr(clip, "probe_video", lambda _: {"streams": [{
        "width": 1920, "height": 1080, "r_frame_rate": "60/1",
        "duration": str(duration), "nb_read_frames": str(count),
    }]})
    monkeypatch.setattr(clip, "unique_frames", lambda _: min(count, 95))
    monkeypatch.setattr(clip, "extract_jpeg", lambda video, seconds, out, **kw: out.write_bytes(b"jpeg"))


@pytest.mark.parametrize("rerun_exit", [0, 1, 3, 130])
def test_record_rerun_publishes_only_completed_outputs(clip, monkeypatch, tmp_path, capsys, rerun_exit):
    fake_record_outputs(clip, monkeypatch)
    generation = b"first"
    staged = []
    final_paths = [tmp_path / f"test-clip.{ext}" for ext in ("mp4", "jpg", "json")]

    def capture(spec, wid, path, *args):
        assert path.parent == tmp_path
        assert path.match("test-clip.partial-*.mp4")
        assert path not in staged
        staged.append(path)
        path.write_bytes(generation + b" mp4")

    def jpeg(video, seconds, dest, **kwargs):
        assert video.read_bytes() == generation + b" mp4"
        assert dest == video.with_suffix(".jpg")
        dest.write_bytes(generation + b" jpeg")
        if generation == b"second" and rerun_exit == 130:
            signal.raise_signal(signal.SIGINT)

    monkeypatch.setattr(clip, "capture_video", capture)
    monkeypatch.setattr(clip, "extract_jpeg", jpeg)
    assert clip.record(recipe(), 30500, 5, tmp_path, identity_check=False) == 0
    first = [path.read_bytes() for path in final_paths]
    assert first[:2] == [b"first mp4", b"first jpeg"]
    capsys.readouterr()

    generation = b"second"
    monkeypatch.setattr(clip, "unique_frames", lambda _: 96)
    spec = recipe(durationS=5 if rerun_exit == 3 else 4)
    if rerun_exit == 1:
        monkeypatch.setattr(clip, "bridge_call", lambda *_: (False, "restore failed"))
        spec["teardown"] = [call("Close")]
    assert clip.record(spec, 30500, 5, tmp_path, identity_check=False) == rerun_exit
    failed = tmp_path / "test-clip.failed.json"
    assert not list(tmp_path.glob("*.partial*"))
    if rerun_exit in (1, 130):
        assert [path.read_bytes() for path in final_paths] == first
        evidence = json.loads(failed.read_text())
        assert evidence.get("interrupted", False) is (rerun_exit == 130)
        assert evidence["mediaPublished"] is False
        assert str(failed) in capsys.readouterr().out
    else:
        second = [path.read_bytes() for path in final_paths]
        assert second[:2] == [b"second mp4", b"second jpeg"]
        assert json.loads(second[2])["uniqueFrames"] == 96
        assert not failed.exists()


def test_publication_error_restores_previous_outputs(clip, monkeypatch, tmp_path):
    fake_record_outputs(clip, monkeypatch)
    final_paths = [tmp_path / f"test-clip.{ext}" for ext in ("mp4", "jpg", "json")]
    for path in final_paths:
        path.write_bytes(path.name.encode())
    replace = clip.os.replace

    def fail_final_sidecar(source, destination):
        if destination == final_paths[-1]:
            raise OSError("cannot publish sidecar")
        replace(source, destination)

    monkeypatch.setattr(clip.os, "replace", fail_final_sidecar)
    with pytest.raises(OSError, match="cannot publish sidecar"):
        clip.record(recipe(), 30500, 5, tmp_path, identity_check=False)
    assert [path.read_bytes() for path in final_paths] == [path.name.encode() for path in final_paths]
    assert sorted(path.name for path in tmp_path.iterdir()) == [
        "test-clip.failed.json", "test-clip.jpg", "test-clip.json", "test-clip.mp4",
    ]


@pytest.mark.parametrize(("issued", "exit_code"), [(8, 3), (9, 0)])
def test_camera_lag_exit_threshold(clip, monkeypatch, tmp_path, issued, exit_code):
    stats = dict(scheduled=10, issued=issued, ok=issued, skipped=10-issued)
    fake_record_outputs(clip, monkeypatch, camera_stats=stats)
    assert clip.record(recipe(), 30500, 5, tmp_path, identity_check=False) == exit_code
    evidence = json.loads((tmp_path / "test-clip.json").read_text())
    assert evidence["cameraCalls"] == stats
    assert ("camera_lag" in evidence["warnings"]) is (exit_code == 3)


@pytest.mark.parametrize(("count", "exit_code", "expected_seeks"), [(1, 3, [0]), (240, 0, [1.6, 0])])
def test_poster_failure_leaves_evidence_and_preserves_exit_status(
        clip, monkeypatch, tmp_path, count, exit_code, expected_seeks):
    fake_record_outputs(clip, monkeypatch, count=count)
    seeks = []
    old_poster = tmp_path / "test-clip.jpg"
    old_poster.write_bytes(b"stale jpeg")
    sidecar = tmp_path / "test-clip.json"

    def jpeg(video, seconds, dest, **kwargs):
        assert video.with_suffix(".json").is_file()
        assert not sidecar.exists()
        seeks.append(seconds)
        raise clip.ClipError("no frame")

    monkeypatch.setattr(clip, "extract_jpeg", jpeg)
    assert clip.record(recipe(), 30500, 5, tmp_path, identity_check=False) == exit_code
    assert seeks == pytest.approx(expected_seeks)
    evidence = json.loads(sidecar.read_text())
    assert evidence["warnings"] == (["short", "poster_failed"] if exit_code == 3 else ["poster_failed"])
    assert not old_poster.exists()


def test_frames_reject_existing_jpeg_when_ffmpeg_writes_nothing(clip, monkeypatch, tmp_path):
    path = tmp_path / "frame-01.jpg"
    path.write_bytes(b"stale jpeg")
    monkeypatch.setattr(clip, "checked_output", lambda *_: "")
    with pytest.raises(clip.ClipError, match="produced no frame"):
        clip.extract_jpeg(tmp_path / "input.mp4", 0, path)


@pytest.mark.parametrize(("bound", "owner", "expect"), [
    (30502, 444, True), (30501, 444, False), (30502, 999, False),
])
def test_identity_requires_live_bound_port_and_instance_ownership(clip, monkeypatch, bound, owner, expect):
    def output(command, label, timeout, **kwargs):
        if command[1].endswith("call.py"):
            assert command[2:] == ["--port", "30502", "status"]
            return json.dumps({"ok": True, "data": {"socket": {
                "boundPort": bound, "portOverride": 30501, "state": "listening",
            }}})
        if command[1].endswith("/tmc"):
            assert command[2:] == ["status", "-i", "5", "--json"]
            return json.dumps({"instances": {"5": {"game_pids": [333], "wineserver_pids": [444]}}})
        assert command[0] == "ss"
        return f'LISTEN 0 4096 127.0.0.1:30502 0.0.0.0:* users:(("wineserver",pid={owner},fd=3))\n'

    monkeypatch.setattr(clip, "checked_output", output)
    if expect:
        proof = clip.verify_identity(30502, 5)
        assert (proof["boundPort"], proof["wantedPort"], proof["portOverride"], proof["listenerPids"]) == (
            30502, 30500, 30501, [444])
    else:
        with pytest.raises(clip.ClipError, match="identity.*30502"):
            clip.verify_identity(30502, 5)


def test_failed_identity_does_not_make_bridge_mutations(clip, monkeypatch, tmp_path):
    def reject(*args):
        raise clip.ClipError("identity mismatch")

    monkeypatch.setattr(clip, "verify_identity", reject, raising=False)
    monkeypatch.setattr(clip, "bridge_call", lambda *a: pytest.fail("called tool on unverified bridge"))
    monkeypatch.setattr(clip, "resolve_window", lambda *a: pytest.fail("resolved unverified window"))
    with pytest.raises(clip.ClipError, match="identity mismatch"):
        clip.record(recipe(setup=[call("Open")], teardown=[call("Close")]), 30500, 5, tmp_path)


def test_interrupt_during_ffmpeg_spawn_reaps_child(clip, monkeypatch, tmp_path):
    class Child:
        returncode = None

        def poll(self):
            return self.returncode

        def terminate(self):
            self.returncode = -signal.SIGTERM

        def wait(self, timeout=None):
            assert self.returncode is not None
            return self.returncode

    child = Child()
    old_handler = signal.getsignal(signal.SIGINT)

    def start(*args, **kwargs):
        signal.raise_signal(signal.SIGINT)
        return child

    monkeypatch.setattr(clip.subprocess, "Popen", start)
    monkeypatch.setattr(clip, "resolve_window", lambda _: 12345)
    assert clip.record(recipe(), 30500, 5, tmp_path, identity_check=False) == 130
    assert child.returncode == -signal.SIGTERM
    assert signal.getsignal(signal.SIGINT) == old_handler



def test_two_sigints_during_capture_are_safe_with_event_locks_held(clip, tmp_path):
    # Guard against a deadlock in a subprocess so a regression cannot hang pytest.
    script = r"""
import signal
import subprocess
import sys
import threading
from contextlib import ExitStack
from pathlib import Path

sys.path.insert(0, sys.argv[1])
import clip

clip.LOCK_DIR = Path(sys.argv[3])
real_event = threading.Event
locks = []
teardown = []

def event():
    instance = real_event()
    locks.append(instance._cond)
    return instance

class Encoder:
    returncode = None

    def wait(self, timeout):
        if self.returncode is not None:
            return self.returncode
        with ExitStack() as stack:
            for lock in locks:
                stack.enter_context(lock)
            signal.raise_signal(signal.SIGINT)
            signal.raise_signal(signal.SIGINT)
        raise subprocess.TimeoutExpired("ffmpeg", timeout)

    def poll(self):
        return self.returncode

    def terminate(self):
        self.returncode = -signal.SIGTERM

encoder = Encoder()
threading.Event = event
clip.subprocess.Popen = lambda *a, **kw: encoder
clip.resolve_window = lambda _: 12345
clip.bridge_call = lambda port, entry: (teardown.append(entry["tool"]) is None, "")
original_handler = signal.getsignal(signal.SIGINT)
spec = dict(id="test-clip", durationS=4, setup=[], camera={"kind": "static"},
            teardown=[dict(tool=tool, input={}) for tool in ("Close", "Restore")])
assert clip.record(spec, 30500, 5, Path(sys.argv[2]), identity_check=False) == 130
assert teardown == ["Close", "Restore"]
assert encoder.returncode == -signal.SIGTERM
assert signal.getsignal(signal.SIGINT) == original_handler
"""
    result = subprocess.run([sys.executable, "-B", "-c", script, str(clip.ROOT / "tools"),
                             str(tmp_path), str(clip.LOCK_DIR)], capture_output=True, text=True, timeout=4)
    assert result.returncode == 0, result.stderr
    assert result.stderr.count("clip: interrupted") == 1


def test_instance_display_reads_the_game_pid_environment(clip, monkeypatch, tmp_path):
    """A lease on a nested Xwayland: the capture display is the game's own DISPLAY when that X socket exists; the
    desktop :0 otherwise (unknown pid, no DISPLAY, or a dead display)."""
    real_path = clip.Path

    class FakePath(type(real_path())):
        def read_bytes(self):
            if str(self) == "/proc/4242/environ":
                return b"HOME=/x\0DISPLAY=:105\0TM_INSTANCE=5\0"
            if str(self) == "/proc/4343/environ":
                return b"DISPLAY=:107\0"
            raise FileNotFoundError(str(self))

        def exists(self):
            return str(self) == "/tmp/.X11-unix/X105"

    monkeypatch.setattr(clip, "Path", FakePath)
    assert clip.instance_display([4242]) == ":105"
    assert clip.instance_display([4343]) == ":0"  # its display is not live
    assert clip.instance_display([1]) == ":0"
    assert clip.instance_display(None) == ":0"
    env = clip.capture_env(":105")
    assert env["DISPLAY"] == ":105" and "XAUTHORITY" not in env
