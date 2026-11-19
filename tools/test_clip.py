import importlib
import json
import subprocess

import pytest


@pytest.fixture
def clip():
    return importlib.import_module("clip")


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


@pytest.mark.parametrize("failure", [RuntimeError("capture broke"), KeyboardInterrupt()])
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
        clip.record(spec, 30500, 5, tmp_path)
    assert seen == [(30500, "Open"), (30500, "Close")]
    assert not list(tmp_path.iterdir())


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
        clip.record(spec, 30500, 5, tmp_path)
    assert seen == ["Open", "Close", "Restore"]


def test_record_publishes_short_sidecar_and_exits_three(clip, tmp_path, monkeypatch):
    fake_probe = {"streams": [{"width": 1920, "height": 1080, "r_frame_rate": "60/1",
                               "duration": "3.5", "nb_read_frames": "210"}]}
    monkeypatch.setattr(clip, "resolve_window", lambda instance: 12345)
    monkeypatch.setattr(clip, "bridge_call", lambda *_: (True, ""))

    def capture(spec, wid, path, invoke):
        path.write_bytes(b"mp4")
        return []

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
    assert clip.main(["record", "test-clip", "--out", str(tmp_path)]) == 3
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
