"""Builds and stages the gn-gallery fixture map (T18): the pillar/wall/road fixtures the world gates
and A18-A30 frame.

The original gn-gallery.Map.Gbx lived only in a dead lease's userdir, so the map is now reproducible:
`build_gallery` places the blocks on a blank stadium editor map through the bridge (EditNewMap +
PlaceBlock + SaveMapAs), and the saved .Map.Gbx is committed at tests/fixtures/gn-gallery.Map.Gbx so
`stage_gallery` can copy it into a fresh lease's userdir without rebuilding.

The blocks (the T17 geometry, grid coordinates): a StructureBase pillar at (24, 9..12, 24) — one
column, four blocks tall — a 3x2 DecoWallBase wall at x 23..25 / z 26, and 16 RoadTechStraight at
x 24 / z 28..43.
"""
import json
import os
import shutil
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FIXTURE = ROOT / "tests" / "fixtures" / "gn-gallery.Map.Gbx"

GALLERY_MAP = "MCP/gn-gallery.Map.Gbx"

PILLAR = {"name": "Stadium", "variant": "StructureBase"}   # grid (24, 9..12, 24)
WALL = {"name": "Stadium", "variant": "DecoWallBase"}      # grid x 23..25, z 26, two rows tall
ROAD = {"name": "Stadium", "variant": "RoadTechStraight"}  # grid (24, y, 28..43)


def _place(b, block, x, y, z):
    return b.call("PlaceBlock", {"block": block["name"], "variant": block["variant"], "grid": [x, y, z]})


def build_gallery(b, log=print):
    """Build the fixture on a blank stadium editor map and save it as MCP/gn-gallery.

    The PlaceBlock argument names are checked against the bridge's tool list before use: this file
    must never guess a schema the live bridge rejects (the lease is a shared resource; a malformed
    call wastes a full editor round trip).
    """
    listing = b.ok("ListTools", {})
    schema = None
    for tool in listing.get("tools", []):
        if tool.get("name") == "PlaceBlock":
            schema = tool.get("inputSchema") or tool.get("input_schema")
    if schema is None:
        raise AssertionError("the bridge lists no PlaceBlock; cannot build the fixture map")
    have = set((schema.get("properties") or {}).keys())
    need = {"block", "grid"}
    if not need <= have:
        raise AssertionError(f"PlaceBlock schema has {sorted(have)}; need {sorted(need)} (adapt fixture_map.py)")
    # The variant argument name: 'variant' when the schema has it, else the block name carries it.
    variant_key = "variant" if "variant" in have else None

    def place(block, x, y, z):
        payload = {"block": block["name"], "grid": [x, y, z]}
        if variant_key:
            payload[variant_key] = block["variant"]
        return b.call("PlaceBlock", payload)

    b.ok("EditNewMap", {})
    t0 = time.monotonic()
    while time.monotonic() - t0 < 60 and b.ok("GetMode", {})["mode"] != "MapEditor":
        time.sleep(2.0)
    b.call("WaitUntil", {"condition": "editorReady", "timeoutMs": 60000})

    placed = failed = 0
    for y in range(9, 13):          # the pillar: one column, four blocks tall
        r = place(PILLAR, 24, y, 24)
        placed += int(bool(r.get("success")))
        failed += int(not r.get("success"))
    for y in range(2):              # the wall: 3 wide, 2 tall, at z 26
        for x in range(23, 26):
            r = place(WALL, x, 8 + y, 26)
            placed += int(bool(r.get("success")))
            failed += int(not r.get("success"))
    for z in range(28, 44):         # the road: 16 straight pieces at x 24
        r = place(ROAD, 24, 8, z)
        placed += int(bool(r.get("success")))
        failed += int(not r.get("success"))
    log(f"fixture_map: placed {placed} blocks ({failed} rejected)")
    if placed == 0:
        raise AssertionError("PlaceBlock rejected every block; check the bridge's block naming")

    r = b.call("SaveMapAs", {"name": "gn-gallery", "folder": "MCP"})
    if not r.get("success"):
        raise AssertionError(f"SaveMapAs failed: {r!r}")
    return r


def user_maps_dir():
    """The lease's Trackmania user dir holding Maps/, derived from OPENPLANET_DIR. None when absent."""
    op_dir = os.environ.get("OPENPLANET_DIR", "")
    if not op_dir:
        return None
    for base in [Path(op_dir)] + list(Path(op_dir).parents)[:6]:
        candidate = base / "Documents" / "Trackmania"
        if (candidate / "Maps").is_dir():
            return candidate / "Maps"
        # Some prefixes nest one level differently; accept a Trackmania dir with Maps anywhere shallow.
        if base.name == "Trackmania" and (base / "Maps").is_dir():
            return base / "Maps"
    return None


def stage_gallery(log=print):
    """Copy the committed fixture into the lease's userdir. True when it landed."""
    if not FIXTURE.is_file():
        return False
    maps = user_maps_dir()
    if maps is None:
        log(f"fixture_map: no user Maps dir found from OPENPLANET_DIR; cannot stage {FIXTURE}")
        return False
    dest = maps / "MCP" / "gn-gallery.Map.Gbx"
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(FIXTURE, dest)
    log(f"fixture_map: staged {dest}")
    return True


def harvest_gallery(log=print):
    """Copy a freshly built map back to tests/fixtures, so the committed fixture tracks the builder."""
    maps = user_maps_dir()
    if maps is None:
        log("fixture_map: no user Maps dir; the built map stays on the lease only")
        return False
    src = maps / "MCP" / "gn-gallery.Map.Gbx"
    if not src.is_file():
        return False
    FIXTURE.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(src, FIXTURE)
    log(f"fixture_map: harvested to {FIXTURE}")
    return True


def ensure_gallery_map(b, log=print):
    """Make MCP/gn-gallery.Map.Gbx exist on this lease: the committed fixture first, a build second.

    Returns "staged" or "built" (the caller reopens the map afterwards).
    """
    r = b.call("FileExists", {"path": GALLERY_MAP})
    if r.get("success") and bool(r.get("output", {}).get("exists")):
        return "present"
    if stage_gallery(log):
        r = b.call("FileExists", {"path": GALLERY_MAP})
        if r.get("success") and bool(r.get("output", {}).get("exists")):
            return "staged"
    build_gallery(b, log)
    harvest_gallery(log)
    return "built"
