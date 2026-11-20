"""Stages the Draw3D consumer fixture (tests/fixtures/draw3d-consumer) as one or two plugins next to the pack,
and loads them through tm-control-mcp's ControlPlugin. The second copy (`draw3d-consumer-b`, pack D3FixtureB)
uses the same source with another id, for the G4 two-consumer checks.
"""
import os
from pathlib import Path
import shutil
import time

ROOT = Path(__file__).resolve().parents[2]
FIXTURE = ROOT / "tests" / "fixtures" / "draw3d-consumer"
FIXTURES = {"draw3d-consumer": "D3Fixture", "draw3d-consumer-b": "D3FixtureB"}


def plugins_dir():
    op = os.environ.get("OPENPLANET_DIR", "").strip()
    if not op:  # fail closed: never stage into a default (the user's primary) prefix
        raise RuntimeError("OPENPLANET_DIR must be set explicitly to the lease's OpenplanetNext")
    return Path(op) / "Plugins"


def stage(plugin_id):
    """Copies the fixture to Plugins/<plugin_id>/ with the plugin's own name in info.toml."""
    dest = plugins_dir() / plugin_id
    if dest.is_symlink():
        raise RuntimeError(f"refusing to stage into a symlink: {dest}")
    if dest.exists():
        shutil.rmtree(dest)
    shutil.copytree(FIXTURE, dest)
    manifest = (FIXTURE / "info.toml").read_text()
    if plugin_id != "draw3d-consumer":
        manifest = manifest.replace('name = "Draw3D consumer fixture"', f'name = "Draw3D consumer fixture ({plugin_id})"')
    (dest / "info.toml").write_text(manifest)
    return dest


def load(bridge, plugin_id, timeout_s=20.0):
    """Stages and (re)loads one fixture; returns its pack id once its tools answer."""
    stage(plugin_id)
    bridge.raw("ControlPlugin", {"action": "load", "id": plugin_id}, timeout=30.0)
    pack = FIXTURES[plugin_id]
    deadline = time.monotonic() + timeout_s
    last = None
    while time.monotonic() < deadline:
        last = bridge.raw(f"{pack}.Versions", {}, timeout=5.0)
        if last.get("ok") is True and last["data"]["result"].get("success") is True:
            return pack
        time.sleep(0.5)
    raise AssertionError(f"fixture {plugin_id} did not register {pack}: {last}")


def unload(bridge, plugin_id):
    return bridge.raw("ControlPlugin", {"action": "unload", "id": plugin_id}, timeout=30.0)


def export(bridge, pack, tool, payload, typed=False):
    """The export's own result object for Draw3D::<tool>(payload), called from the fixture's dispatch."""
    out = bridge.ok(f"{pack}.{'Typed' if typed else 'Call'}", {"tool": tool, "input": payload})
    return out
