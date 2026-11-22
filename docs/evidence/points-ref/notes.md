# pointsRef live gate (2026-11-23)

- **Lease:** l6-1795368720, instance 6, port 30600.
- **Maps:** the main menu (validation reads need no map) and then a blank `EditNewMap` stadium map, unsaved and
  left with BackToMainMenu. No existing map was loaded.
- **Files:** copies of Present's recordings in lease 6's overlay
  `PluginStorage/tm-mcp-pack-presentations/car-paths/`: `ch7e.json` (from `out/demo/ch7e-car-path.json`) and
  `v21-prefix.json` (from `out/demo/track-v2.1-car-path-prefix.json`). The overlay is wiped when the lease stops.

## Cross-plugin read (gate 1): passes

| Call | Result |
|---|---|
| `SamplePath {pointsRef: ch7e.json /draw/0/points, at: [0, 0.5, 1]}` | success; length 0.00999 m (see below) |
| `CreateScene` with `car0.pointsRef` = ch7e | success |
| `Inspect` | `pointsRef` as sent; `pointsLoaded {count 200, bytes 4189, fnv1a 0bdb83fd}`; Python counts 200 points too |
| `GetScene` | the object has `pointsRef` and no `points` |
| `file: "../tm-mcp-pack-3d/x.json"` | `bad_value` at `objects[0].pointsRef.file` |
| `file: "C:/x.json"` | `bad_value` at `objects[0].pointsRef.file` |
| `file: ".../nope.json"` | `bad_reference`; hint "Put the file under C:/users/steamuser/OpenplanetNext/PluginStorage/" |

## Drawn

`v21-prefix-pointsref.jpg` is the 2.1 km v2.1 drive (200 points, `pointsLoaded` fnv1a `7a45122b`), drawn from
`v21-prefix.json` as a screen stroke with a moving dash on the blank map. It sits at Present's track
coordinates, so on an empty stadium it floats over the grass; the point is the file-to-world path.

## Finding for Present

`out/demo/ch7e-car-path.json` has one `draw` entry, and its 200 points are all the start position
(1040, 42, 464), so the path is 1 cm long. Either the recording stopped before the car moved, or `car_path.py`
cut at the wrong place. `track-v2.1-car-path-prefix.json` is a real drive (2122.6 m).

## Suite

- **RED:** the 4 new tests against a stub, 265 passed / 4 failed. The failures were "Unknown key" for
  pointsRef, plus the stub's empty storage folder.
- **GREEN:** 269 passed / 0 failed; openplanet-lsp 0 errors/warnings on the staged bytes.

## Independent review (gpt-sol, source-only): ship, 4 Low

- **Fixed:** the 4 MiB cap is re-checked after the read, because the file can grow between Size and Read.
  A mutation run confirms the new tick catches it: with the re-check removed, the suite reads 268 passed / 1 failed
  (`limit_points` instead of `limit_file`).
- **Already fixed before the review landed:** Windows device names (`nul.json` reached the NUL device in a live
  probe) and segments ending in `.`.
- **Pinned by new ticks:**
  - A GetScene round trip, re-sending the scene's own objects (same points and digest).
  - A patch re-reads the file.
  - A patch after the file is removed fails with `bad_reference` and changes nothing.
  - A read that fails after Size succeeded.
  - The 256-character name limit.
- **Noted, by design:** a patch is not file-independent, and symlinks inside PluginStorage are followed (anyone
  who can plant one already has filesystem access).
- **Suite:** 269 passed / 0 failed; openplanet-lsp 0 errors/warnings; staged bytes == source.
