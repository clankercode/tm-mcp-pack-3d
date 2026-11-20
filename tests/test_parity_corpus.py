"""Host-only checks of the export parity corpus (spec 06 § Parity requirement): at least 40 inputs, covering
every export, every object kind and every ApplyScene op, regenerated identically by make_parity.py."""
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
PARITY = ROOT / "tests" / "parity"
EXPORTS = {"Status", "CreateScene", "ApplyScene", "SetLayer", "SetPlayback", "GetScene", "ListScenes", "CloseScene",
           "Inspect", "SamplePath", "Project"}


def cases():
    return [json.loads(p.read_text()) for p in sorted(PARITY.glob("[0-9][0-9]-*.json"))]


def objects(case):
    for c in [case["input"], *case.get("setup", [])]:
        yield from c.get("objects", [])
        for op in c.get("ops", []):
            if "object" in op:
                yield op["object"]


def test_at_least_40_cases():
    assert len(cases()) >= 40


def test_every_export_kind_and_op_covered():
    cs = cases()
    assert {c["tool"] for c in cs} == EXPORTS
    assert {o["kind"] for c in cs for o in objects(c)} == {"box", "path", "sphere", "ring", "callout"}
    ops = {op["op"] for c in cs for op in c["input"].get("ops", [])}
    assert ops == {"put", "patch", "remove", "removeWhere"}
    assert {c["input"]["action"] for c in cs if c["tool"] == "SetPlayback"} >= {"play", "pause", "rate", "seek"}


def test_no_demo_and_scene_placeholder():
    for c in cases():
        assert c["tool"] != "Demo"
        if "scene" in c["input"]:
            assert c["input"]["scene"] == "{scene}"


def test_generator_is_reproducible(tmp_path):
    before = {p.name: p.read_text() for p in PARITY.glob("[0-9][0-9]-*.json")}
    subprocess.run([sys.executable, "-B", str(PARITY / "make_parity.py")], check=True, capture_output=True)
    after = {p.name: p.read_text() for p in PARITY.glob("[0-9][0-9]-*.json")}
    assert before == after
