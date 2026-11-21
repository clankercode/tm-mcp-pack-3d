# G8 solo row: the world layer in solo play on a School mode map

**Result: PASS (Observed), 2026-11-21, lease l7-1795251670 (instance 7, port 30700, display :107).**

## Map
- **Map:** School #01 by Miss-tm (author time 4.429 s), uid `vqxvpntW8rkSOgOfJwsTaH3_Jrj`.
- **Source:** `GetSchoolModeMaps {includeDetails:true}`, club 9, campaign 35357 "School Campaign". The live fetch returned 25 maps, and this is the shortest of them.
- **Download:** fetched from its `fileUrl` (mapId `33099cc6-…`, sha256 `d5283c51…`). The GBX header carries the uid.
- **Staging:** saved in the lease as `Maps/School/School_vqxvpntW8rkSOgOfJwsTaH3_Jrj.Map.Gbx`, which passes `solo_map_allowed`.
- **Live check:** after PlayMap, `GetMode` read mode `Race`, selfHosted true, `TM_PlayMap_Local`, `mapUid` equal to the School uid. It still matched after the shots. The driver aborts to the menu on any mismatch.

## Build
- **Plugin:** `./build.sh dev` into the lease gave `draw3d_0101_2615feff`.
- **Self-check:** `SELFCHECK SUITE: tm-mcp-pack-3d, 249 passed, 0 failed`, with no game-side compile errors.
- **Frame limit:** MaxFPS was set to 120; the measured average was 44.7 fps.

## Rows
The driver is `tests/live/g8_solo.py`. Each shot is a world-layer sphere anchored to `car:viewed` with `frame:"car"`.

| still | camera | sphere | world available | depth state | depth | Inspect | magenta px |
|---|---|---|---|---|---|---|---|
| solo-cam1 | cam1 (chase) | r 0.8, [0,1,6] | true | 1 | 1920×1058 fmt 19 | onscreen | 7291 |
| solo-cam1-ground-cut | cam1 | r 1.2, [0,0,6] | true | 1 | 1920×1058 | onscreen | 11030 |
| solo-cam3 | cam3 (in-car) | r 0.8, [0,1,6] | true | 1 | 1920×1058 | onscreen | 25613 |
| solo-cam3-ground-cut | cam3 | r 1.2, [0,0,6] | true | 1 | 1920×1058 | onscreen | 35826 |

The two ground-cut stills are centred on the road. In both, the road hides the sphere's lower half along a clean horizontal edge, so the world layer's depth test works in solo play. I reviewed every still.

## Findings
- **First attempt drew nothing (harness bug, fixed).** The first attempt used the G8 gate's offset `[0,1,6]` in the default `frame:"world"`. That means 6 m along world +z, but School #01's spawn faces −x, so the sphere sat beside the car. `Draw3D.Inspect` reported `offscreen`, the capture had 0 magenta px, and Status showed `framesDrawn 0`. Even so, `available`/`sceneDepthState` alone would have scored that run a PASS. Two fixes:
  - `g8_solo.py` and `gates.g8_solo_and_pause` now use `frame:"car"`.
  - `g8_solo.py` also requires at least 200 magenta px per row.
- **Camera:** the spawn camera was cam3 (in-car). `ControlPlayCamera set_mode` with the overlay hidden switched to cam1 and back, and both switches read back true.
- **No finish:** the car had no input and stayed on the line. The HUD shows CP 0/1 throughout, and nothing was driven.
- **Not covered:** a moving car, and the pause frame (`g8_solo_and_pause` covers pause; not re-run here).
