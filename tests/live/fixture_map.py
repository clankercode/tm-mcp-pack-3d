"""Builds and stages the gn-gallery fixture map (T18): the pillar/wall/road fixtures the world gates
and A18-A30 frame.

The original gn-gallery.Map.Gbx lived only in a dead lease's userdir, so the map is now reproducible:
`build_gallery` places the blocks on a blank stadium editor map through the bridge (EditNewMap +
PlaceBlock + SaveMapAs), and the saved .Map.Gbx is committed at tests/fixtures/gn-gallery.Map.Gbx so
`stage_gallery` can copy it into a fresh lease's userdir without rebuilding.

The blocks (the T17 geometry; grid y 8 is the ground layer of a blank stadium map, so everything
builds at y >= 9): a StructureBase pillar at (24, 9..12, 24) — world y 8..40 — a 3x2 DecoWallBase
wall at x 23..25 / y 9..10 / z 26 — world y 8..24, matching the T17 evidence's "top y 24" — and 16
RoadTechStraight at (24, 9, 28..43).

Bridge schemas are verified against tm-control-mcp's McpTools.as (ListTools carries no schema):
PlaceBlock {blockName, x, y, z (grid int3), dir (default North), allowDestruction},
FindBlockModels {query, limit, includeTerrain, terrainOnly}, GetBlocks {x, y, z, radius, world,
query, isFree, limit}, SaveMapAs {name, folder, fileName, overwrite}, EditNewMap {environment,
decoration, ...}.
"""
import json
import os
import shutil
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FIXTURE = ROOT / "tests" / "fixtures" / "gn-gallery.Map.Gbx"

GALLERY_MAP = "MCP/gn-gallery.Map.Gbx"

PILLAR = "StructureBase"    # grid (24, 9..12, 24)
WALL = "DecoWallBase"       # grid x 23..25, z 26, two rows tall
ROAD = "RoadTechStraight"   # grid (24, 8, 28..43)


def resolve_block(b, model_name, log=print):
    """The editor's model name for a T17 short name (exact match first; the fuzzy search lists
    DecoWallBaseIce/Grass/Dirt ahead of plain DecoWallBase, and the T17 wall is the wood one)."""
    r = b.ok("FindBlockModels", {"query": model_name, "limit": 8})
    models = [m for m in (r.get("models") or []) if isinstance(m, dict) and m.get("name")]
    for m in models:
        if m["name"].lower() == model_name.lower():
            return m["name"]
    return models[0]["name"] if models else model_name


def build_gallery(b, log=print):
    """Build the fixture on a blank stadium editor map and save it as MCP/gn-gallery."""
    r = b.call("EditNewMap", {"environment": "Stadium"})  # default decoration (48x48Day failed to preload here)
    if not r.get("success") and "DIALOG" in json.dumps(r):
        b.call("SaveMapFlow", {"save": False})  # a dirty editor map asks before being left
        r = b.ok("EditNewMap", {"environment": "Stadium"})
    t0 = time.monotonic()
    while time.monotonic() - t0 < 60 and b.ok("GetMode", {})["mode"] != "MapEditor":
        time.sleep(2.0)
    b.ok("WaitUntil", {"condition": "editorReady", "timeoutMs": 60000})

    names = {n: resolve_block(b, n, log) for n in (PILLAR, WALL, ROAD)}
    for short, full in names.items():
        log(f"fixture_map: {short} -> {full}")

    placements = []          # what was asked for, with what the editor answered
    def place(model, x, y, z):
        r = b.call("PlaceBlock", {"blockName": names[model], "x": x, "y": y, "z": z})
        ok = bool(r.get("success")) and bool(r.get("output", {}).get("placed"))
        placements.append({"model": model, "grid": [x, y, z], "placed": ok})
        return ok

    for y in range(9, 13):          # the pillar: one column, four blocks tall (world y 8..40)
        place(PILLAR, 24, y, 24)
    for y in range(2):              # the wall: 3 wide, 2 tall, at z 26 (world y 8..24, top y 24)
        for x in range(23, 26):
            place(WALL, x, 9 + y, 26)
    for z in range(28, 44):         # the road: 16 straight pieces at x 24 (one above the ground)
        place(ROAD, 24, 9, z)
    placed = sum(1 for p in placements if p["placed"])
    log(f"fixture_map: placed {placed}/{len(placements)} blocks "
        f"({[p['grid'] for p in placements if not p['placed']] or 'none rejected'})")
    if placed < len(placements):
        raise AssertionError(f"PlaceBlock rejected some blocks: {placements}")
    if placed == 0:
        raise AssertionError("PlaceBlock rejected every block; check the bridge's block naming")

    r = b.call("SaveMapAs", {"name": "gn-gallery", "folder": "MCP"})
    if not r.get("success"):
        raise AssertionError(f"SaveMapAs failed: {r!r}")
    return placements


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
    # A fresh prefix has Documents/ but no Trackmania/Maps yet (T16): name it; stage_gallery creates it.
    for base in [Path(op_dir)] + list(Path(op_dir).parents)[:6]:
        if (base / "Documents").is_dir():
            return base / "Documents" / "Trackmania" / "Maps"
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
