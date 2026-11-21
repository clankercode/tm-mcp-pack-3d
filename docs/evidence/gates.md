# Draw3D runtime gates (spec 08 § Runtime gates)

<!-- SUMMARY BEGIN -->

| Gate | Question | Result | Claim |
|---|---|---|---|
| G0 | D3_DrawNow() from Render() inside the game's Present | **PASS** | Observed |
| G1 | alignment during fast motion; packet freshness | **PASS** | Observed |
| G10 | the world layer survives the lifecycle (R77 world) | **PASS** | Observed |
| G2 | context state restored | **PASS** | Observed (live, over the static pixels) + Exercised (per-path sentinels) |
| G3 | callouts above native marks | **PASS** | Observed |
| G4 | export owner attribution | **PASS** | Observed |
| G5 | map epoch transitions | **PASS** | Observed |
| G6 | .op install loads its DLL | **PASS** | Observed, R98 |
| G7 | coexistence with EppLines | **PASS** | Observed |
| G8 | the scene depth is this frame's, in every context (R77 world) | **PASS** | Observed |
| G9 | world occlusion is frame-aligned under motion (R77 world) | **PASS** | Observed |

Native eligibility (spec 02 § Draw path) needs G0–G3. Compiled table: `kGatesPassed` in `src/BuildProfiles.as`. Sections below are appended per run; the newest section for a gate is the result.

<!-- SUMMARY END -->
## G1: PASS (Observed)

*Does the native draw stay aligned with the snapshot camera during fast motion, and do frames get their packet?*

- orbit capture 00 at h≈214°: sphere 798.5,457.1 dot 799.4,456.5 offset 1.02 px
- orbit capture 01 at h≈19°: sphere 1331.1,509.6 dot 1331.8,509.0 offset 0.97 px
- orbit capture 02 at h≈177°: sphere 660.0,470.0 dot 661.0,469.5 offset 1.17 px
- orbit capture 03 at h≈316°: sphere 1306.7,479.7 dot 1307.5,479.0 offset 1.06 px
- orbit capture 04: duplicate frame (same sphere position as an earlier grab); not counted
- orbit capture 05: duplicate frame (same sphere position as an earlier grab); not counted
- orbit capture 06: duplicate frame (same sphere position as an earlier grab); not counted
- orbit capture 07 at h≈174°: sphere 675.8,467.9 dot 677.0,467.2 offset 1.43 px
- orbit capture 08 at h≈15°: sphere 1340.2,495.5 dot 1340.9,494.7 offset 1.12 px
- orbit capture 09 at h≈183°: sphere 647.5,472.2 dot 648.6,471.4 offset 1.36 px
- orbit capture 10 at h≈11°: sphere 1320.0,483.8 dot 1321.0,483.0 offset 1.28 px
- orbit capture 11 at h≈223°: sphere 752.8,460.0 dot 753.9,459.4 offset 1.26 px
- orbit capture 12 at h≈47°: sphere 1307.2,518.0 dot 1308.0,517.5 offset 0.97 px
- orbit capture 13 at h≈242°: sphere 898.1,453.3 dot 899.1,452.6 offset 1.24 px
- orbit capture 14 at h≈94°: sphere 1208.6,534.1 dot 1209.4,533.2 offset 1.16 px
- orbit capture 15: duplicate frame (same sphere position as an earlier grab); not counted
- steady window: {'drawOpportunities': 3078, 'framesDrawn': 3078, 'missedOpportunities': 0, 'packetsAccepted': 3078, 'packetsRejected': 0} → missed rate 0.00000 (budget < 1/500 = 0.002) over 96 s
- sphere screen-x spread across orbit captures: 693 px (must move for the check to mean anything)
- offsets measured 12/16 distinct frames, worst 1.43 px (budget ≤ 2 px at 1080p)
- Captures (raw, not committed): `docs/evidence/raw/gates/G1/orbit-00.png`, `docs/evidence/raw/gates/G1/orbit-01.png`, `docs/evidence/raw/gates/G1/orbit-02.png`, `docs/evidence/raw/gates/G1/orbit-03.png`, `docs/evidence/raw/gates/G1/orbit-04.png`, `docs/evidence/raw/gates/G1/orbit-05.png`, `docs/evidence/raw/gates/G1/orbit-06.png`, `docs/evidence/raw/gates/G1/orbit-07.png`, `docs/evidence/raw/gates/G1/orbit-08.png`, `docs/evidence/raw/gates/G1/orbit-09.png`, `docs/evidence/raw/gates/G1/orbit-10.png`, `docs/evidence/raw/gates/G1/orbit-11.png`, `docs/evidence/raw/gates/G1/orbit-12.png`, `docs/evidence/raw/gates/G1/orbit-13.png`, `docs/evidence/raw/gates/G1/orbit-14.png`, `docs/evidence/raw/gates/G1/orbit-15.png`
- Previews: `docs/evidence/gates/G1/orbit-00.jpg`, `docs/evidence/gates/G1/orbit-05.jpg`

```json
{
 "window": {
  "drawOpportunities": 3078,
  "framesDrawn": 3078,
  "missedOpportunities": 0,
  "packetsAccepted": 3078,
  "packetsRejected": 0
 },
 "final": {
  "strokeSegs": 0,
  "msaa": 4,
  "overlayH": 1080,
  "wrongThreadCalls": 0,
  "lastPacketBytes": 13600,
  "binds": 15,
  "pinned": 1,
  "abiVersion": 65536,
  "drawOpportunities": 76378,
  "deviceLost": 0,
  "cpuUsLast": 126.7,
  "state": 1,
  "backbufferFormat": 91,
  "size": 92,
  "missedOpportunities": 50887,
  "translucentVerts": 0,
  "overlayW": 1920,
  "framesDrawn": 19792,
  "packetsRejected": 0,
  "solidVerts": 672,
  "packetsAccepted": 25491,
  "gpuMsLast": 0,
  "resizes": 0
 }
}
```

## G2: PASS (Observed (live, over the static pixels) + Exercised (per-path sentinels))

*Is all context state restored?*

- attempt 1
- per path (native render test, WARP under isolated Wine, `just native-render`): state_restore_sentinels PASS; ['PASSED: 493 checks, 0 failed']
- compared pixels: 247929 (12.0% of the frame): identical across 6 A grabs at this view and 2 at other camera angles, eroded 4 px (the opaque game UI), mark box excluded
- reference: 6 A frames of this run + 18 earlier scene-free grabs of the same view
- B-1.png: max |diff| vs A-0 1 LSB (0 px over 1 LSB); 0 px outside the A frames' own range ± 1 LSB (max excess 0 LSB)
- B-3.png: max |diff| vs A-0 1 LSB (0 px over 1 LSB); 0 px outside the A frames' own range ± 1 LSB (max excess -1 LSB)
- B-5.png: max |diff| vs A-0 1 LSB (0 px over 1 LSB); 0 px outside the A frames' own range ± 1 LSB (max excess -1 LSB)
- B window counters: {'drawOpportunities': 962, 'framesDrawn': 962, 'missedOpportunities': 0, 'packetsAccepted': 962, 'packetsRejected': 0}
- B window counters: {'drawOpportunities': 504, 'framesDrawn': 504, 'missedOpportunities': 0, 'packetsAccepted': 504, 'packetsRejected': 0}
- B window counters: {'drawOpportunities': 500, 'framesDrawn': 500, 'missedOpportunities': 0, 'packetsAccepted': 500, 'packetsRejected': 0}
- R39 parked gaps stay parked (not re-tested here).
- **Limitation (T14 review M8):** the live comparison covers only the opaque game UI, 12% of the frame. The 3D view drifts
  up to 255 LSB between grabs, so state leaking into the game's 3D pass (blend, depth, rasterizer on scene geometry) is not
  observed live; that part of G2 rests on the per-path native sentinels (`state_restore_sentinels`). Also, grabs were not
  then rejected for byte-identical repeats (fix round 1 added that to `evidence.capture`).
- Captures (raw, not committed): `docs/evidence/raw/gates/G2/try0/A-0.png`, `docs/evidence/raw/gates/G2/try0/A-2.png`, `docs/evidence/raw/gates/G2/try0/A-4.png`, `docs/evidence/raw/gates/G2/try0/A-6.png`, `docs/evidence/raw/gates/G2/try0/A-7.png`, `docs/evidence/raw/gates/G2/try0/A-8.png`, `docs/evidence/raw/gates/G2/try0/B-1.png`, `docs/evidence/raw/gates/G2/try0/B-3.png`, `docs/evidence/raw/gates/G2/try0/B-5.png`, `docs/evidence/raw/gates/G2/try0/A-rot135.png`, `docs/evidence/raw/gates/G2/try0/A-rot225.png`
- Previews: `docs/evidence/gates/G2/B-pass-every-frame.jpg`

```json
{
 "passWindow": {
  "drawOpportunities": 962,
  "framesDrawn": 962,
  "missedOpportunities": 0,
  "packetsAccepted": 962,
  "packetsRejected": 0
 },
 "final": {
  "strokeSegs": 0,
  "msaa": 4,
  "overlayH": 1080,
  "wrongThreadCalls": 0,
  "lastPacketBytes": 160,
  "binds": 15,
  "pinned": 1,
  "abiVersion": 65536,
  "drawOpportunities": 195444,
  "deviceLost": 0,
  "cpuUsLast": 1,
  "state": 1,
  "backbufferFormat": 91,
  "size": 92,
  "missedOpportunities": 139141,
  "translucentVerts": 0,
  "overlayW": 1920,
  "framesDrawn": 50371,
  "packetsRejected": 0,
  "solidVerts": 0,
  "packetsAccepted": 56303,
  "gpuMsLast": 0,
  "resizes": 0
 },
 "comparedPixels": 247929,
 "maxDiffLsb": {
  "maxVsA0": [
   1,
   1,
   1
  ],
  "pxOutsideARange": [
   0,
   0,
   0
  ]
 }
}
```

## G0: PARTIAL (Observed (pixels, alignment, thread, steadiness); nesting not observed)

*Can D3_DrawNow() from Render() produce correct pixels, inside the game's Present?*

- box: projected corner bounds (np.float64(818.3), np.float64(375.1), np.float64(1101.7), np.float64(615.4)), magenta pixel bounds (np.int64(817), np.int64(374), np.int64(1102), np.int64(615)), worst edge error 1.3 px (budget 4 px), 49542 px
- path: nearest green pixel to each projected vertex [0.2, 0.5, 0.6] px (budget 5 px)
- 600-frame window: {'drawOpportunities': 1404, 'framesDrawn': 1404, 'missedOpportunities': 0, 'packetsAccepted': 1404, 'packetsRejected': 0}; box pixel counts across 8 grabs [49551, 49551, 49448, 49448, 49447, 49447, 49495, 49516] (spread 0.0021, budget 0.01)
- wrongThreadCalls 0 (must be 0: every D3_* call on the one owner thread)
- game state unchanged: the per-path sentinel check is native `state_restore_sentinels` (G2) and the live empty-packet diff (G2); see G2
- nested inside Present: NOT OBSERVED by this build (needs the DEV call-stack diagnostic; decision pending with team-lead). Spec 02 § Draw path documents Openplanet calling Render() from its Present hook.
- Captures (raw, not committed): `docs/evidence/raw/gates/G0/static.png`
- Previews: `docs/evidence/gates/G0/static.jpg`

```json
{
 "window": {
  "drawOpportunities": 1404,
  "framesDrawn": 1404,
  "missedOpportunities": 0,
  "packetsAccepted": 1404,
  "packetsRejected": 0
 },
 "final": {
  "strokeSegs": 16,
  "msaa": 4,
  "overlayH": 1080,
  "wrongThreadCalls": 0,
  "lastPacketBytes": 1648,
  "binds": 15,
  "pinned": 1,
  "abiVersion": 65536,
  "drawOpportunities": 198410,
  "deviceLost": 0,
  "cpuUsLast": 67.6,
  "state": 1,
  "backbufferFormat": 91,
  "size": 92,
  "missedOpportunities": 140182,
  "translucentVerts": 0,
  "overlayW": 1920,
  "framesDrawn": 52296,
  "packetsRejected": 0,
  "solidVerts": 36,
  "packetsAccepted": 58228,
  "gpuMsLast": 0,
  "resizes": 0
 }
}
```

## G3: PASS (Observed)

*Do callouts appear above native marks?*

- sphere pixels without the callout 28679; with it, 3044 of them are darkened below 60% by the pill fill drawn over the sphere
- Captures (raw, not committed): `docs/evidence/raw/gates/G3/pill.png`, `docs/evidence/raw/gates/G3/no-pill.png`
- Previews: `docs/evidence/gates/G3/pill.jpg`

```json
{
 "final": {
  "strokeSegs": 0,
  "msaa": 4,
  "overlayH": 1080,
  "wrongThreadCalls": 0,
  "lastPacketBytes": 160,
  "binds": 15,
  "pinned": 1,
  "abiVersion": 65536,
  "drawOpportunities": 199814,
  "deviceLost": 0,
  "cpuUsLast": 0.7,
  "state": 1,
  "backbufferFormat": 91,
  "size": 92,
  "missedOpportunities": 140253,
  "translucentVerts": 0,
  "overlayW": 1920,
  "framesDrawn": 53627,
  "packetsRejected": 0,
  "solidVerts": 0,
  "packetsAccepted": 59561,
  "gpuMsLast": 0,
  "resizes": 0
 }
}
```

## G5: PASS (Observed)

*Does the map epoch behave as specified?*

- editor → test-drive → editor: expected kept, got kept (mapEpoch 11 → 11) — playgroundStarted=True, alive during the drive=True OK
- first save of a new map: expected kept, got kept (mapEpoch 11 → 11) — saved=true OK
- replacement unsaved map: expected cleared, got cleared (mapEpoch 11 → 13) OK
- switching maps (g5-b → g5-a): expected cleared, got cleared (mapEpoch 13 → 15) — mode MapEditor OK
- same-UID reload without a menu visit: expected cleared, got cleared (mapEpoch 15 → 17) — OpenMapInEditor on the open map's own file OK
- same map reopened from the menu: expected cleared, got cleared (mapEpoch 17 → 19) — alive at the menu=False OK

```json
{
 "transitions": [
  {
   "transition": "editor \u2192 test-drive \u2192 editor",
   "expected": "kept",
   "got": "kept",
   "epochBefore": 11,
   "epochAfter": 11,
   "ok": true,
   "detail": "playgroundStarted=True, alive during the drive=True"
  },
  {
   "transition": "first save of a new map",
   "expected": "kept",
   "got": "kept",
   "epochBefore": 11,
   "epochAfter": 11,
   "ok": true,
   "detail": "saved=true"
  },
  {
   "transition": "replacement unsaved map",
   "expected": "cleared",
   "got": "cleared",
   "epochBefore": 11,
   "epochAfter": 13,
   "ok": true,
   "detail": ""
  },
  {
   "transition": "switching maps (g5-b \u2192 g5-a)",
   "expected": "cleared",
   "got": "cleared",
   "epochBefore": 13,
   "epochAfter": 15,
   "ok": true,
   "detail": "mode MapEditor"
  },
  {
   "transition": "same-UID reload without a menu visit",
   "expected": "cleared",
   "got": "cleared",
   "epochBefore": 15,
   "epochAfter": 17,
   "ok": true,
   "detail": "OpenMapInEditor on the open map's own file"
  },
  {
   "transition": "same map reopened from the menu",
   "expected": "cleared",
   "got": "cleared",
   "epochBefore": 17,
   "epochAfter": 19,
   "ok": true,
   "detail": "alive at the menu=False"
  }
 ]
}
```

## G4: PASS (Observed)

*Does Meta::ExecutingPlugin() inside an export identify the caller?*

- PASS test_owner_is_the_consumer: owner is plugin:draw3d-consumer; MCP sees no_such_scene for the same name; the consumer's worker runs as draw3d-consumer (R66 own-context dispatch)
- PASS test_g4_two_consumers_same_name_stay_separate: two consumers, one name, two scenes; typed exports attribute alike; unloading consumer-b removes only its scenes within 1 s
- PASS test_builders_produce_valid_objects: typed builders run inside the consumer
- every scene operation through the exports (parity corpus): 49 cases passed; owner differs by design
- run on the current DEV build: 56 passed, 1 skipped in 115.12s (0:01:55) (log `docs/evidence/raw/gates/G4/pytest.log`)

## G7: PASS (Observed)

*Do we coexist with EppLines?*

- EppLines via EppFxDev's tooling channel; soak 300 s of test-drive per step
- EppLines image at start: epp_lines-1072F.dll (0x1072F)
- EppFxDev settings before: {'S_Card': False, 'S_CardPresent': False} (restored at the end)
- 0-baseline: game alive True; Draw3D native, framesDrawn +130 in 2 s, magenta mark 7588 px, EppLines card 44178 white px (expected on), wrongThreadCalls 0; EppLines epp_lines-1072F.dll status 'UpdateSceneEngine pose -> camera -> emit', draw_calls 0, hook threads [1172, 1172, 1, 1117845] → OK
- step 1-epp-after-d3: EppFxDev unloaded, then loaded while Draw3D is bound
- 1-epp-after-d3: game alive True; Draw3D native, framesDrawn +140 in 2 s, magenta mark 7588 px, EppLines card 44358 white px (expected on), wrongThreadCalls 0; EppLines epp_lines-1072F.dll status 'UpdateSceneEngine pose -> camera -> emit', draw_calls 0, hook threads [1172, 1172, 1, 2812710] → OK
- step 2-d3-after-epp: Draw3D unloaded, then loaded while EppLines is live
- 2-d3-after-epp: game alive True; Draw3D native, framesDrawn +120 in 2 s, magenta mark 7588 px, EppLines card 44113 white px (expected on), wrongThreadCalls 0; EppLines epp_lines-1072F.dll status 'UpdateSceneEngine pose -> camera -> emit', draw_calls 0, hook threads [1172, 1172, 1, 4397010] → OK
- step 3-epp-retire: EppLines native retirement while Draw3D is bound (hooks out, image mapped)
- 3-epp-retire: game alive True; Draw3D native, framesDrawn +124 in 2 s, magenta mark 7618 px, EppLines card 8862 white px (expected off), wrongThreadCalls 0; EppLines epp_lines-1072F.dll status 'DLL retired: hooks out, image stays mapped until the game exits. Set the file name and Load.', draw_calls 0, hook threads [] → OK
- step 4-epp-reload: EppLines loaded again after retirement
- 4-epp-reload: game alive True; Draw3D native, framesDrawn +122 in 2 s, magenta mark 7582 px, EppLines card 44233 white px (expected on), wrongThreadCalls 0; EppLines epp_lines-10731.dll status 'UpdateSceneEngine pose -> camera -> emit', draw_calls 0, hook threads [1172, 1172, 1, 1618294] → OK
- step 5-d3-unload-first: unload order: Draw3D first, then back
- 5-d3-unload-first: game alive True; Draw3D native, framesDrawn +110 in 2 s, magenta mark 7582 px, EppLines card 44134 white px (expected on), wrongThreadCalls 0; EppLines epp_lines-10731.dll status 'UpdateSceneEngine pose -> camera -> emit', draw_calls 0, hook threads [1172, 1172, 1, 3703199] → OK
- step 6-epp-unload-first: unload order: EppFxDev first, then back
- 6-epp-unload-first: game alive True; Draw3D native, framesDrawn +118 in 2 s, magenta mark 7582 px, EppLines card 44177 white px (expected on), wrongThreadCalls 0; EppLines epp_lines-10731.dll status 'UpdateSceneEngine pose -> camera -> emit', draw_calls 0, hook threads [1172, 1172, 1, 5643388] → OK
- draw order observed: Draw3D's sphere over EppLines' card wherever they overlap (Draw3D runs in Render(), inside Openplanet's Present hook, after EppLines' present-pass card); see the captures
- Captures (raw, not committed): `docs/evidence/raw/gates/G7/0-baseline.png`, `docs/evidence/raw/gates/G7/1-epp-after-d3.png`, `docs/evidence/raw/gates/G7/2-d3-after-epp.png`, `docs/evidence/raw/gates/G7/3-epp-retire.png`, `docs/evidence/raw/gates/G7/4-epp-reload.png`, `docs/evidence/raw/gates/G7/5-d3-unload-first.png`, `docs/evidence/raw/gates/G7/6-epp-unload-first.png`
- Previews: `docs/evidence/gates/G7/0-baseline.jpg`

```json
{
 "steps": [
  {
   "tag": "0-baseline",
   "draw3d": {
    "binds": 24,
    "framesDrawn": 69799,
    "missedOpportunities": 168353,
    "wrongThreadCalls": 0
   },
   "epp": {
    "status": "UpdateSceneEngine pose -> camera -> emit",
    "dll_live": "epp_lines-1072F.dll",
    "dll_version": 67375,
    "hook_threads": [
     1172,
     1172,
     1,
     1117845
    ],
    "scene": {
     "draw_calls": 0,
     "dispatches": 0,
     "words": [
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      6,
      0,
      513,
      0,
      4
     ],
     "depth_unavailable_layers": 0,
     "stage_name": "EPP_FX_STAGE_NEVER",
     "live_layers": 6,
     "stage": 0,
     "uploaded_bytes": 0,
     "primitives": 0,
     "gpu_vertex_buffer_kib": 4,
     "decoded_texture_kib": 0,
     "live_textures": 0,
     "layer_records_kib": 513,
     "return_code": 0
    }
   },
   "mag": 7588,
   "card": 44178
  },
  {
   "tag": "1-epp-after-d3",
   "draw3d": {
    "binds": 24,
    "framesDrawn": 82921,
    "missedOpportunities": 168353,
    "wrongThreadCalls": 0
   },
   "epp": {
    "status": "UpdateSceneEngine pose -> camera -> emit",
    "dll_live": "epp_lines-1072F.dll",
    "dll_version": 67375,
    "hook_threads": [
     1172,
     1172,
     1,
     2812710
    ],
    "scene": {
     "draw_calls": 0,
     "dispatches": 0,
     "words": [
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      6,
      0,
      513,
      0,
      4
     ],
     "depth_unavailable_layers": 0,
     "stage_name": "EPP_FX_STAGE_NEVER",
     "live_layers": 6,
     "stage": 0,
     "uploaded_bytes": 0,
     "primitives": 0,
     "gpu_vertex_buffer_kib": 4,
     "decoded_texture_kib": 0,
     "live_textures": 0,
     "layer_records_kib": 513,
     "return_code": 0
    }
   },
   "mag": 7588,
   "card": 44358
  },
  {
   "tag": "2-d3-after-epp",
   "draw3d": {
    "binds": 25,
    "framesDrawn": 95034,
    "missedOpportunities": 168353,
    "wrongThreadCalls": 0
   },
   "epp": {
    "status": "UpdateSceneEngine pose -> camera -> emit",
    "dll_live": "epp_lines-1072F.dll",
    "dll_version": 67375,
    "hook_threads": [
     1172,
     1172,
     1,
     4397010
    ],
    "scene": {
     "draw_calls": 0,
     "dispatches": 0,
     "words": [
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      6,
      0,
      513,
      0,
      4
     ],
     "depth_unavailable_layers": 0,
     "stage_name": "EPP_FX_STAGE_NEVER",
     "live_layers": 6,
     "stage": 0,
     "uploaded_bytes": 0,
     "primitives": 0,
     "gpu_vertex_buffer_kib": 4,
     "decoded_texture_kib": 0,
     "live_textures": 0,
     "layer_records_kib": 513,
     "return_code": 0
    }
   },
   "mag": 7588,
   "card": 44113
  },
  {
   "tag": "3-epp-retire",
   "draw3d": {
    "binds": 25,
    "framesDrawn": 107972,
    "missedOpportunities": 168353,
    "wrongThreadCalls": 0
   },
   "epp": {
    "status": "DLL retired: hooks out, image stays mapped until the game exits. Set the file name and Load.",
    "dll_live": "epp_lines-1072F.dll",
    "dll_version": 67375,
    "hook_threads": [],
    "scene": {
     "draw_calls": 0,
     "dispatches": 0,
     "words": [
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      6,
      0,
      513,
      0,
      4
     ],
     "depth_unavailable_layers": 0,
     "stage_name": "EPP_FX_STAGE_NEVER",
     "live_layers": 6,
     "stage": 0,
     "uploaded_bytes": 0,
     "primitives": 0,
     "gpu_vertex_buffer_kib": 4,
     "decoded_texture_kib": 0,
     "live_textures": 0,
     "layer_records_kib": 513,
     "return_code": 0
    }
   },
   "mag": 7618,
   "card": 8862
  },
  {
   "tag": "4-epp-reload",
   "draw3d": {
    "binds": 25,
    "framesDrawn": 120864,
    "missedOpportunities": 168353,
    "wrongThreadCalls": 0
   },
   "epp": {
    "status": "UpdateSceneEngine pose -> camera -> emit",
    "dll_live": "epp_lines-10731.dll",
    "dll_version": 67377,
    "hook_threads": [
     1172,
     1172,
     1,
     1618294
    ],
    "scene": {
     "draw_calls": 0,
     "dispatches": 0,
     "words": [
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      6,
      0,
      513,
      0,
      4
     ],
     "depth_unavailable_layers": 0,
     "stage_name": "EPP_FX_STAGE_NEVER",
     "live_layers": 6,
     "stage": 0,
     "uploaded_bytes": 0,
     "primitives": 0,
     "gpu_vertex_buffer_kib": 4,
     "decoded_texture_kib": 0,
     "live_textures": 0,
     "layer_records_kib": 513,
     "return_code": 0
    }
   },
   "mag": 7582,
   "card": 44233
  },
  {
   "tag": "5-d3-unload-first",
   "draw3d": {
    "binds": 26,
    "framesDrawn": 134307,
    "missedOpportunities": 168353,
    "wrongThreadCalls": 0
   },
   "epp": {
    "status": "UpdateSceneEngine pose -> camera -> emit",
    "dll_live": "epp_lines-10731.dll",
    "dll_version": 67377,
    "hook_threads": [
     1172,
     1172,
     1,
     3703199
    ],
    "scene": {
     "draw_calls": 0,
     "dispatches": 0,
     "words": [
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      6,
      0,
      513,
      0,
      4
     ],
     "depth_unavailable_layers": 0,
     "stage_name": "EPP_FX_STAGE_NEVER",
     "live_layers": 6,
     "stage": 0,
     "uploaded_bytes": 0,
     "primitives": 0,
     "gpu_vertex_buffer_kib": 4,
     "decoded_texture_kib": 0,
     "live_textures": 0,
     "layer_records_kib": 513,
     "return_code": 0
    }
   },
   "mag": 7582,
   "card": 44134
  },
  {
   "tag": "6-epp-unload-first",
   "draw3d": {
    "binds": 26,
    "framesDrawn": 149353,
    "missedOpportunities": 168353,
    "wrongThreadCalls": 0
   },
   "epp": {
    "status": "UpdateSceneEngine pose -> camera -> emit",
    "dll_live": "epp_lines-10731.dll",
    "dll_version": 67377,
    "hook_threads": [
     1172,
     1172,
     1,
     5643388
    ],
    "scene": {
     "draw_calls": 0,
     "dispatches": 0,
     "words": [
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      6,
      0,
      513,
      0,
      4
     ],
     "depth_unavailable_layers": 0,
     "stage_name": "EPP_FX_STAGE_NEVER",
     "live_layers": 6,
     "stage": 0,
     "uploaded_bytes": 0,
     "primitives": 0,
     "gpu_vertex_buffer_kib": 4,
     "decoded_texture_kib": 0,
     "live_textures": 0,
     "layer_records_kib": 513,
     "return_code": 0
    }
   },
   "mag": 7582,
   "card": 44177
  }
 ]
}
```

## G0: FAIL (Observed)

*Can D3_DrawNow() from Render() produce correct pixels, inside the game's Present?*

- box: projected corner bounds (np.float64(818.3), np.float64(375.1), np.float64(1101.7), np.float64(615.4)), magenta pixel bounds (np.int64(818), np.int64(375), np.int64(1102), np.int64(615)), worst edge error 0.4 px (budget 4 px), 49398 px
- path: nearest green pixel to each projected vertex [0.2, 0.5, 0.6] px (budget 5 px)
- 600-frame window: {'drawOpportunities': 1442, 'framesDrawn': 1442, 'missedOpportunities': 0, 'packetsAccepted': 1442, 'packetsRejected': 0}; box pixel counts across 8 grabs [49398, 49412, 49439, 49474, 49452, 49428, 49469, 49482] (spread 0.0017, budget 0.01)
- wrongThreadCalls 0 (must be 0: every D3_* call on the one owner thread)
- game state unchanged: the per-path sentinel check is native `state_restore_sentinels` (G2) and the live empty-packet diff (G2); see G2
- nested inside Present (DEV diagnostic, first D3_DrawNow of the binding, a return address inside the swapchain's Present-slot routine): no; drawThreadId 1172; binds 1
- Captures (raw, not committed): `docs/evidence/raw/gates/G0/static.png`
- Previews: `docs/evidence/gates/G0/static.jpg`

```json
{
 "window": {
  "drawOpportunities": 1442,
  "framesDrawn": 1442,
  "missedOpportunities": 0,
  "packetsAccepted": 1442,
  "packetsRejected": 0
 },
 "final": {
  "presentNested": 2,
  "strokeSegs": 16,
  "msaa": 4,
  "overlayH": 1080,
  "wrongThreadCalls": 0,
  "lastPacketBytes": 1648,
  "binds": 1,
  "pinned": 1,
  "abiVersion": 65536,
  "drawOpportunities": 1967,
  "deviceLost": 0,
  "cpuUsLast": 34.5,
  "drawThreadId": 1172,
  "state": 1,
  "backbufferFormat": 91,
  "size": 100,
  "missedOpportunities": 0,
  "translucentVerts": 0,
  "overlayW": 1920,
  "framesDrawn": 1967,
  "packetsRejected": 0,
  "solidVerts": 36,
  "packetsAccepted": 1967,
  "gpuMsLast": 0,
  "resizes": 0
 }
}
```

> **Superseded (detector false negative, not a product failure).** A scratch probe on l5 (output in
> `docs/evidence/gates/G0/probe/`) showed `RtlCaptureStackBackTrace` stops two frames up, at Openplanet's
> script-call stub (`Openplanet.dll+0x45ccfe`, no unwind data), so it never saw the Present chain. A raw stack scan
> from `Render()` found it: Trackmania.exe → slot-8 routine (`epp_lines-10731.dll+0x4ff0`, EppLines' hook over
> Openplanet's; return address +0x25d) → xpp_render → Openplanet JIT thunk → frame driver → plugin `Render()`;
> the `Update()` control had no return address in the slot-8 routine. The detector now scans the live stack
> (spec 03 § Gate G0 diagnostic; `draw3d_0100_9d15d387.dll`); the rerun below reads `yes`.

## G0: PASS (Observed)

*Can D3_DrawNow() from Render() produce correct pixels, inside the game's Present?*

- box: projected corner bounds (np.float64(818.3), np.float64(375.1), np.float64(1101.7), np.float64(615.4)), magenta pixel bounds (np.int64(818), np.int64(375), np.int64(1102), np.int64(615)), worst edge error 0.4 px (budget 4 px), 49399 px
- path: nearest green pixel to each projected vertex [0.2, 0.5, 0.6] px (budget 5 px)
- 600-frame window: {'drawOpportunities': 1222, 'framesDrawn': 1222, 'missedOpportunities': 0, 'packetsAccepted': 1222, 'packetsRejected': 0}; box pixel counts across 8 grabs [49399, 49439, 49472, 49443, 49435, 49435, 49481, 49483] (spread 0.0017, budget 0.01)
- wrongThreadCalls 0 (must be 0: every D3_* call on the one owner thread)
- game state unchanged: the per-path sentinel check is native `state_restore_sentinels` (G2) and the live empty-packet diff (G2); see G2
- nested inside Present (DEV diagnostic, first D3_DrawNow of the binding, a return address inside the swapchain's Present-slot routine): yes; drawThreadId 1172; binds 1
- Captures (raw, not committed): `docs/evidence/raw/gates/G0/static.png`
- Previews: `docs/evidence/gates/G0/static.jpg`

```json
{
 "window": {
  "drawOpportunities": 1222,
  "framesDrawn": 1222,
  "missedOpportunities": 0,
  "packetsAccepted": 1222,
  "packetsRejected": 0
 },
 "final": {
  "presentNested": 1,
  "strokeSegs": 16,
  "msaa": 4,
  "overlayH": 1080,
  "wrongThreadCalls": 0,
  "lastPacketBytes": 1648,
  "binds": 1,
  "pinned": 1,
  "abiVersion": 65536,
  "drawOpportunities": 1727,
  "deviceLost": 0,
  "cpuUsLast": 48.8,
  "drawThreadId": 1172,
  "state": 1,
  "backbufferFormat": 91,
  "size": 100,
  "missedOpportunities": 0,
  "translucentVerts": 0,
  "overlayW": 1920,
  "framesDrawn": 1727,
  "packetsRejected": 0,
  "solidVerts": 36,
  "packetsAccepted": 1727,
  "gpuMsLast": 0,
  "resizes": 0
 }
}
```

## G0: PASS (Observed)

*Can D3_DrawNow() from Render() produce correct pixels, inside the game's Present?*

- box: projected corner bounds (np.float64(818.3), np.float64(375.1), np.float64(1101.7), np.float64(615.4)), magenta pixel bounds (np.int64(818), np.int64(375), np.int64(1102), np.int64(615)), worst edge error 0.4 px (budget 4 px), 49446 px
- path: nearest green pixel to each projected vertex [0.2, 0.5, 0.6] px (budget 5 px)
- 600-frame window: {'drawOpportunities': 1150, 'framesDrawn': 1150, 'missedOpportunities': 0, 'packetsAccepted': 1150, 'packetsRejected': 0}; box pixel counts across 8 grabs [49446, 49481, 49481, 49481, 49470, 49470, 49398, 49398] (spread 0.0017, budget 0.01)
- wrongThreadCalls 0 (must be 0: every D3_* call on the one owner thread)
- game state unchanged: the per-path sentinel check is native `state_restore_sentinels` (G2) and the live empty-packet diff (G2); see G2
- nested inside Present (DEV diagnostic, first D3_DrawNow of the binding, a return address inside the swapchain's Present-slot routine): yes; drawThreadId 1172; binds 1
- Captures (raw, not committed): `docs/evidence/raw/gates/G0/static.png`
- Previews: `docs/evidence/gates/G0/static.jpg`

```json
{
 "window": {
  "drawOpportunities": 1150,
  "framesDrawn": 1150,
  "missedOpportunities": 0,
  "packetsAccepted": 1150,
  "packetsRejected": 0
 },
 "final": {
  "presentNested": 1,
  "strokeSegs": 16,
  "msaa": 4,
  "overlayH": 1080,
  "wrongThreadCalls": 0,
  "lastPacketBytes": 1648,
  "binds": 1,
  "pinned": 1,
  "abiVersion": 65536,
  "drawOpportunities": 2063,
  "deviceLost": 0,
  "cpuUsLast": 64.8,
  "drawThreadId": 1172,
  "state": 1,
  "backbufferFormat": 91,
  "size": 100,
  "missedOpportunities": 0,
  "translucentVerts": 0,
  "overlayW": 1920,
  "framesDrawn": 2063,
  "packetsRejected": 0,
  "solidVerts": 36,
  "packetsAccepted": 2063,
  "gpuMsLast": 0,
  "resizes": 0
 }
}
```

## G0 probe (I6): PASS (Observed) — control: EppLines 10732 live (hooks on tid 1156), XppRender loaded

*Can D3_DrawNow() from Render() produce correct pixels, inside the game's Present?*

- box: projected corner bounds (np.float64(821.2), np.float64(367.4), np.float64(1098.8), np.float64(602.8)), magenta pixel bounds (np.int64(820), np.int64(367), np.int64(1099), np.int64(602)), worst edge error 1.2 px (budget 4 px), 47402 px
- path: nearest green pixel to each projected vertex [0.6, 0.3, 0.6] px (budget 5 px)
- 600-frame window: {'drawOpportunities': 1548, 'framesDrawn': 1548, 'missedOpportunities': 0, 'packetsAccepted': 1548, 'packetsRejected': 0}; box pixel counts across 8 grabs [47549, 47544, 47480, 47456, 47571, 47571, 47569, 47402] (spread 0.0036, budget 0.01)
- wrongThreadCalls 0 (must be 0: every D3_* call on the one owner thread)
- game state unchanged: the per-path sentinel check is native `state_restore_sentinels` (G2) and the live empty-packet diff (G2); see G2
- nested inside Present (DEV diagnostic, first D3_DrawNow of the binding, a return address inside the swapchain's Present-slot routine): yes; drawThreadId 1156; binds 5
- Captures (raw, not committed): `docs/evidence/raw/gates/G0/static.png`
- Previews: `docs/evidence/gates/G0/static.jpg`

```json
{
 "window": {
  "drawOpportunities": 1548,
  "framesDrawn": 1548,
  "missedOpportunities": 0,
  "packetsAccepted": 1548,
  "packetsRejected": 0
 },
 "final": {
  "presentNested": 1,
  "strokeSegs": 16,
  "msaa": 4,
  "overlayH": 1058,
  "wrongThreadCalls": 0,
  "lastPacketBytes": 1648,
  "binds": 5,
  "pinned": 1,
  "abiVersion": 65536,
  "drawOpportunities": 71791,
  "deviceLost": 0,
  "cpuUsLast": 52.3,
  "drawThreadId": 1156,
  "state": 1,
  "backbufferFormat": 91,
  "size": 100,
  "missedOpportunities": 33989,
  "translucentVerts": 0,
  "overlayW": 1920,
  "framesDrawn": 35772,
  "packetsRejected": 0,
  "solidVerts": 36,
  "packetsAccepted": 37802,
  "gpuMsLast": 0,
  "resizes": 0
 }
}
```

## G0 probe (I6): PASS (Observed) — EppLines retired (hooks out, image mapped), Draw3D rebound (binds 6)

*Can D3_DrawNow() from Render() produce correct pixels, inside the game's Present?*

- box: projected corner bounds (np.float64(821.2), np.float64(367.4), np.float64(1098.8), np.float64(602.8)), magenta pixel bounds (np.int64(820), np.int64(367), np.int64(1099), np.int64(602)), worst edge error 1.2 px (budget 4 px), 47402 px
- path: nearest green pixel to each projected vertex [0.6, 0.3, 0.6] px (budget 5 px)
- 600-frame window: {'drawOpportunities': 1568, 'framesDrawn': 1568, 'missedOpportunities': 0, 'packetsAccepted': 1568, 'packetsRejected': 0}; box pixel counts across 8 grabs [47550, 47565, 47453, 47528, 47571, 47571, 47545, 47402] (spread 0.0036, budget 0.01)
- wrongThreadCalls 0 (must be 0: every D3_* call on the one owner thread)
- game state unchanged: the per-path sentinel check is native `state_restore_sentinels` (G2) and the live empty-packet diff (G2); see G2
- nested inside Present (DEV diagnostic, first D3_DrawNow of the binding, a return address inside the swapchain's Present-slot routine): yes; drawThreadId 1156; binds 6
- Captures (raw, not committed): `docs/evidence/raw/gates/G0/static.png`
- Previews: `docs/evidence/gates/G0/static.jpg`

```json
{
 "window": {
  "drawOpportunities": 1568,
  "framesDrawn": 1568,
  "missedOpportunities": 0,
  "packetsAccepted": 1568,
  "packetsRejected": 0
 },
 "final": {
  "presentNested": 1,
  "strokeSegs": 16,
  "msaa": 4,
  "overlayH": 1058,
  "wrongThreadCalls": 0,
  "lastPacketBytes": 1648,
  "binds": 6,
  "pinned": 1,
  "abiVersion": 65536,
  "drawOpportunities": 75823,
  "deviceLost": 0,
  "cpuUsLast": 58.2,
  "drawThreadId": 1156,
  "state": 1,
  "backbufferFormat": 91,
  "size": 100,
  "missedOpportunities": 35844,
  "translucentVerts": 0,
  "overlayW": 1920,
  "framesDrawn": 37948,
  "packetsRejected": 0,
  "solidVerts": 36,
  "packetsAccepted": 39979,
  "gpuMsLast": 0,
  "resizes": 0
 }
}
```

## G0 probe (I6): PASS (Observed) — EppLines retired + XppRender plugin unloaded, Draw3D rebound (binds 7)

*Can D3_DrawNow() from Render() produce correct pixels, inside the game's Present?*

- box: projected corner bounds (np.float64(821.2), np.float64(367.4), np.float64(1098.8), np.float64(602.8)), magenta pixel bounds (np.int64(820), np.int64(367), np.int64(1099), np.int64(603)), worst edge error 1.2 px (budget 4 px), 47571 px
- path: nearest green pixel to each projected vertex [0.6, 0.3, 0.6] px (budget 5 px)
- 600-frame window: {'drawOpportunities': 1482, 'framesDrawn': 1482, 'missedOpportunities': 0, 'packetsAccepted': 1482, 'packetsRejected': 0}; box pixel counts across 8 grabs [47405, 47402, 47403, 47402, 47403, 47560, 47565, 47446] (spread 0.0034, budget 0.01)
- wrongThreadCalls 0 (must be 0: every D3_* call on the one owner thread)
- game state unchanged: the per-path sentinel check is native `state_restore_sentinels` (G2) and the live empty-packet diff (G2); see G2
- nested inside Present (DEV diagnostic, first D3_DrawNow of the binding, a return address inside the swapchain's Present-slot routine): yes; drawThreadId 1156; binds 7
- Captures (raw, not committed): `docs/evidence/raw/gates/G0/static.png`
- Previews: `docs/evidence/gates/G0/static.jpg`

```json
{
 "window": {
  "drawOpportunities": 1482,
  "framesDrawn": 1482,
  "missedOpportunities": 0,
  "packetsAccepted": 1482,
  "packetsRejected": 0
 },
 "final": {
  "presentNested": 1,
  "strokeSegs": 16,
  "msaa": 4,
  "overlayH": 1058,
  "wrongThreadCalls": 0,
  "lastPacketBytes": 1648,
  "binds": 7,
  "pinned": 1,
  "abiVersion": 65536,
  "drawOpportunities": 78835,
  "deviceLost": 0,
  "cpuUsLast": 58.3,
  "drawThreadId": 1156,
  "state": 1,
  "backbufferFormat": 91,
  "size": 100,
  "missedOpportunities": 36751,
  "translucentVerts": 0,
  "overlayW": 1920,
  "framesDrawn": 40052,
  "packetsRejected": 0,
  "solidVerts": 36,
  "packetsAccepted": 42084,
  "gpuMsLast": 0,
  "resizes": 0
 }
}
```

## G0 reproducibility probe (T14 review I6), 2026-11-20 21:13–21:18, lease l5-1795162411, DLL draw3d_0100_f58a7508

Three G0 runs, each after a fresh bind (one-shot diagnostic; M4 clears it on unbind):

| Condition | presentNested | drawThreadId | box edge | frames drawn |
|---|---|---|---|---|
| control: EppLines 10732 live + XppRender loaded | yes | 1156 | 1.2 px | 1548/1548 |
| EppLines retired (G7 step-3 path: hooks out, image mapped) | yes | 1156 | 1.2 px | 1568/1568 |
| EppLines retired + XppRender plugin unloaded | yes | 1156 | 1.2 px | 1482/1482 |

**Not a clean environment.** A stack probe in the third condition (`docs/evidence/gates/G0/probe-clean/`) shows
slot 8 still at `xpp_render.dll+0xa0e0`. Unloading the XppRender plugin freed its import handle, but the hook stays
installed and the image stays mapped. The chain:
- Trackmania.exe+0xaa0782
- → slot-8 routine xpp_render.dll+0xa0e0 (return address +0xeb)
- → RWX trampoline (private, 0x13001f3)
- → Openplanet.dll+0x77de8 (frame driver)
- → … → plugin `Render()`
- → Openplanet.dll+0x45ccfe (script-call stub)
- → D3_DrawNow.

The `Update()` control has no slot-8 return address. Correction to the earlier chain description: with EppLines
live, EppLines' hook sat at slot 8 over xpp_render's; the chain includes xpp_render and this trampoline in both cases.

**Verdict:** YES reproduces with and without EppLines, but every tested environment has a third-party vtable
Present hook at slot 8. A game with no vtable Present hook (Openplanet's inline detour only) needs a game started
without XppRender, which is not possible on this lease (no game restarts). Spec 03's diagnostic paragraph now says the
verdict is environment-dependent: 1 proves nesting, and 2 means "not proven", not "not nested". Lease restored
afterwards: XppRender reloaded (selfcheck 10/10); EppLines reloaded on a fresh image (epp_lines-10731), waiting for a
map to hook.

## G8: FAIL (Observed)

*Is the scene depth read at Present this frame's finished main-view depth, in every context?*

- context raised NameError("name 'G' is not defined"); recorded as not tested
- replay: NOT TESTED — the lease exposes no replay loader (tm-control-mcp has no replay tool)
- render scale 50 %/200 % and AA on: NOT TESTED — the lease exposes no programmatic path to the game's render-scale/AA settings (tm-control-mcp's display tool covers bloom only; the video settings live in the profile Gbx). The strict metric is measured at 100 %.

```json
{
 "contexts": {
  "replay": false,
  "render-scale-50": false,
  "render-scale-200": false,
  "aa-on": false
 },
 "notTested": [
  "replay",
  "render-scale-50",
  "render-scale-200",
  "aa-on"
 ]
}
```

## G8: PARTIAL (Observed)

*Is the scene depth read at Present this frame's finished main-view depth, in every context?*

- editor: world available True (reason 'None'), state 1, depth 1920x1058 fmt 19, cut-edge medians over 3 stills L +0.11 / R -0.11 px (budget ≤ 1.0 px; the detector's own residual is ~±0.5 px, the probe's calibrated colour-vs-depth comparison measured 0.0-0.6 px) → OK
- context raised AssertionError({'path': 'objects[0].anchor', 'error': 'Unknown key.', 'retryable': False, 'hint': 'Remove the key or check its spelling.', 'success': False, 'code': 'bad_request'}); recorded as not tested
- replay: NOT TESTED — the lease exposes no replay loader (tm-control-mcp has no replay tool)
- render scale 50 %/200 % and AA on: NOT TESTED — the lease exposes no programmatic path to the game's render-scale/AA settings (tm-control-mcp's display tool covers bloom only; the video settings live in the profile Gbx). The strict metric is measured at 100 %.
- Captures (raw, not committed): `docs/evidence/raw/gates/G8/editor-0.png`, `docs/evidence/raw/gates/G8/editor-1.png`, `docs/evidence/raw/gates/G8/editor-2.png`
- Previews: `docs/evidence/gates/G8/editor-0.jpg`, `docs/evidence/gates/G8/editor-1.jpg`

```json
{
 "contexts": {
  "editor": true,
  "replay": false,
  "render-scale-50": false,
  "render-scale-200": false,
  "aa-on": false
 },
 "notTested": [
  "replay",
  "render-scale-50",
  "render-scale-200",
  "aa-on"
 ]
}
```

## G8: FAIL (Observed)

*Is the scene depth read at Present this frame's finished main-view depth, in every context?*

- context raised AssertionError("SetEditorCamera {'x': 784, 'y': 24, 'z': 784, 'hAngle': 0, 'vAngle': 15, 'distance': 70}: {'actualMode': 'MapEditor_Test', 'mutated': False, 'error': 'Map editor is in test mode; return to edit mode before changing the editor camera.', 'isTesting': True, 'hint': 'Use ControlValidation requestLeavePlayground to return to edit mode, or GetRenderCamera/ControlPlayCamera for the active play camera.', 'requiredMode': 'MapEditor', 'success': False, 'code': 'EDITOR_CAMERA_INACTIVE'}"); recorded as not tested
- replay: NOT TESTED — the lease exposes no replay loader (tm-control-mcp has no replay tool)
- render scale 50 %/200 % and AA on: NOT TESTED — the lease exposes no programmatic path to the game's render-scale/AA settings (tm-control-mcp's display tool covers bloom only; the video settings live in the profile Gbx). The strict metric is measured at 100 %.

```json
{
 "contexts": {
  "replay": false,
  "render-scale-50": false,
  "render-scale-200": false,
  "aa-on": false
 },
 "notTested": [
  "replay",
  "render-scale-50",
  "render-scale-200",
  "aa-on"
 ]
}
```

## G8: FAIL (Observed)

*Is the scene depth read at Present this frame's finished main-view depth, in every context?*

- editor: world available True (reason 'None'), state 1, depth 1920x1058 — NOT MEASURABLE (no straddling box in the grabs)
- context raised AssertionError({'path': 'objects[0].anchor', 'error': 'Unknown key.', 'retryable': False, 'hint': 'Remove the key or check its spelling.', 'success': False, 'code': 'bad_request'}); recorded as not tested
- replay: NOT TESTED — the lease exposes no replay loader (tm-control-mcp has no replay tool)
- render scale 50 %/200 % and AA on: NOT TESTED — the lease exposes no programmatic path to the game's render-scale/AA settings (tm-control-mcp's display tool covers bloom only; the video settings live in the profile Gbx). The strict metric is measured at 100 %.
- Captures (raw, not committed): `docs/evidence/raw/gates/G8/editor-0.png`, `docs/evidence/raw/gates/G8/editor-1.png`, `docs/evidence/raw/gates/G8/editor-2.png`
- Previews: `docs/evidence/gates/G8/editor-0.jpg`, `docs/evidence/gates/G8/editor-1.jpg`

```json
{
 "contexts": {
  "editor": false,
  "replay": false,
  "render-scale-50": false,
  "render-scale-200": false,
  "aa-on": false
 },
 "notTested": [
  "replay",
  "render-scale-50",
  "render-scale-200",
  "aa-on"
 ]
}
```

## G8: PARTIAL (Observed)

*Is the scene depth read at Present this frame's finished main-view depth, in every context?*

- editor: world available True (reason 'None'), state 1, depth 1920x1058 fmt 19, cut-edge medians over 3 stills L +0.11 / R -0.11 px (budget ≤ 1.0 px; the detector's own residual is ~±0.5 px, the probe's calibrated colour-vs-depth comparison measured 0.0-0.6 px) → OK
- test-drive: world available True (reason 'None'), state 1, depth 1920x1058, car-anchored box drawn 7307 px → OK
- pause: paused False, world available True (reason 'None'), state 1 → FAIL
- solo (Menu): world available True (reason 'None'), state 1, depth 1920x1058 → OK
- context raised TimeoutExpired(['/usr/bin/python3', '-B', '/home/xertrov/src/openplanet/my-plugins/tm-control-mcp/tools/call.py', 'WaitUntil', '{"condition":"editorReady","timeoutMs":60000}', '--host', '127.0.0.1', '--port', '30500', '--timeout', '10.0', '--skip-process-check'], 40.0); recorded as not tested
- replay: NOT TESTED — the lease exposes no replay loader (tm-control-mcp has no replay tool)
- render scale 50 %/200 % and AA on: NOT TESTED — the lease exposes no programmatic path to the game's render-scale/AA settings (tm-control-mcp's display tool covers bloom only; the video settings live in the profile Gbx). The strict metric is measured at 100 %.
- Captures (raw, not committed): `docs/evidence/raw/gates/G8/editor-0.png`, `docs/evidence/raw/gates/G8/editor-1.png`, `docs/evidence/raw/gates/G8/editor-2.png`, `docs/evidence/raw/gates/G8/test-drive.png`, `docs/evidence/raw/gates/G8/pause.png`, `docs/evidence/raw/gates/G8/solo.png`
- Previews: `docs/evidence/gates/G8/editor-0.jpg`, `docs/evidence/gates/G8/editor-1.jpg`

```json
{
 "contexts": {
  "editor": true,
  "test-drive": true,
  "pause": false,
  "solo": true,
  "replay": false,
  "render-scale-50": false,
  "render-scale-200": false,
  "aa-on": false
 },
 "notTested": [
  "replay",
  "render-scale-50",
  "render-scale-200",
  "aa-on"
 ]
}
```

## G8: PARTIAL (Observed)

*Is the scene depth read at Present this frame's finished main-view depth, in every context?*

- editor: world available True (reason 'None'), state 1, depth 1920x1058 fmt 19, cut-edge medians over 3 stills L +0.11 / R -0.11 px (budget ≤ 1.0 px; the detector's own residual is ~±0.5 px, the probe's calibrated colour-vs-depth comparison measured 0.0-0.6 px) → OK
- test-drive: world available True (reason 'None'), state 1, depth 1920x1058, car-anchored box drawn 7306 px → OK
- solo (MapEditor): world available True (reason 'None'), state 1, depth 1920x1058 → OK
- pause: paused False (ControlPause's programmatic menu does not freeze the clocks in this build — the tool's UNPROVEN-live item, observed false); with the menu up the layer stayed available True, state 1
- editor-strict: world available True (reason 'None'), state 1, depth 1920x1058 — NOT MEASURABLE (no straddling box in the grabs)
- replay: NOT TESTED — the lease exposes no replay loader (tm-control-mcp has no replay tool)
- render scale 50 %/200 % and AA on: NOT TESTED — the lease exposes no programmatic path to the game's render-scale/AA settings (tm-control-mcp's display tool covers bloom only; the video settings live in the profile Gbx). The strict metric is measured at 100 %.
- Captures (raw, not committed): `docs/evidence/raw/gates/G8/editor-0.png`, `docs/evidence/raw/gates/G8/editor-1.png`, `docs/evidence/raw/gates/G8/editor-2.png`, `docs/evidence/raw/gates/G8/test-drive.png`, `docs/evidence/raw/gates/G8/solo.png`, `docs/evidence/raw/gates/G8/pause.png`, `docs/evidence/raw/gates/G8/editor-strict-0.png`, `docs/evidence/raw/gates/G8/editor-strict-1.png`, `docs/evidence/raw/gates/G8/editor-strict-2.png`
- Previews: `docs/evidence/gates/G8/editor-0.jpg`, `docs/evidence/gates/G8/editor-1.jpg`

```json
{
 "contexts": {
  "editor": true,
  "test-drive": true,
  "solo": true,
  "pause": false,
  "editor-strict": false,
  "replay": false,
  "render-scale-50": false,
  "render-scale-200": false,
  "aa-on": false
 },
 "notTested": [
  "pause",
  "replay",
  "render-scale-50",
  "render-scale-200",
  "aa-on"
 ]
}
```

## G8: PARTIAL (Observed)

*Is the scene depth read at Present this frame's finished main-view depth, in every context?*

- editor: world available True (reason 'None'), state 1, depth 1920x1058 fmt 19, cut-edge medians over 3 stills L +0.11 / R -0.11 px (budget ≤ 1.0 px; the detector's own residual is ~±0.5 px, the probe's calibrated colour-vs-depth comparison measured 0.0-0.6 px) → OK
- test-drive: world available True (reason 'None'), state 1, depth 1920x1058, car-anchored box drawn 7307 px → OK
- context raised AssertionError("PlayMap t17-g8.Map.Gbx failed: {'output': {'blockedByDialog': False, 'editorWasReady': False, 'unwind': 'timeout', 'started': False, 'menuWaitedMs': 10004, 'dialog': {'dialogKind': 'none', 'blocking': False, 'available': True, 'hasFrame': False, 'dialog': 0}, 'readyWaitedMs': 5024, 'reachedMenu': False}, 'error': 'PlayMap stopped before acting: the game did not reach the main menu.', 'retryable': True, 'hint': 'Poll GetMode until it returns Menu, then call PlayMap again.', 'requiredMode': 'Menu', 'success': False, 'code': 'UNWIND_TIMEOUT'}"); recorded as not tested
- replay: NOT TESTED — the lease exposes no replay loader (tm-control-mcp has no replay tool)
- render scale 50 %/200 % and AA on: NOT TESTED — the lease exposes no programmatic path to the game's render-scale/AA settings (tm-control-mcp's display tool covers bloom only; the video settings live in the profile Gbx). The strict metric is measured at 100 %.
- Captures (raw, not committed): `docs/evidence/raw/gates/G8/editor-0.png`, `docs/evidence/raw/gates/G8/editor-1.png`, `docs/evidence/raw/gates/G8/editor-2.png`, `docs/evidence/raw/gates/G8/test-drive.png`
- Previews: `docs/evidence/gates/G8/editor-0.jpg`, `docs/evidence/gates/G8/editor-1.jpg`

```json
{
 "contexts": {
  "editor": true,
  "test-drive": true,
  "replay": false,
  "render-scale-50": false,
  "render-scale-200": false,
  "aa-on": false
 },
 "notTested": [
  "replay",
  "render-scale-50",
  "render-scale-200",
  "aa-on"
 ]
}
```

## G8: PARTIAL (Observed)

*Is the scene depth read at Present this frame's finished main-view depth, in every context?*

- editor: world available True (reason 'None'), state 1, depth 1920x1058 fmt 19, cut-edge medians over 3 stills L +0.11 / R -0.11 px (budget ≤ 1.0 px; the detector's own residual is ~±0.5 px, the probe's calibrated colour-vs-depth comparison measured 0.0-0.6 px) → OK
- test-drive: world available True (reason 'None'), state 1, depth 1920x1058, car-anchored box drawn 7307 px → OK
- solo (Race): world available True (reason 'None'), state 1, depth 1920x1058 → OK
- pause: paused False (ControlPause's programmatic menu does not freeze the clocks in this build — the tool's UNPROVEN-live item, observed false); with the menu up the layer stayed available True, state 1
- editor-strict: world available True (reason 'None'), state 1, depth 1920x1058 fmt 19, cut-edge medians over 3 stills L +0.11 / R -0.11 px (budget ≤ 1.0 px; the detector's own residual is ~±0.5 px, the probe's calibrated colour-vs-depth comparison measured 0.0-0.6 px) → OK
- replay: NOT TESTED — the lease exposes no replay loader (tm-control-mcp has no replay tool)
- render scale 50 %/200 % and AA on: NOT TESTED — the lease exposes no programmatic path to the game's render-scale/AA settings (tm-control-mcp's display tool covers bloom only; the video settings live in the profile Gbx). The strict metric is measured at 100 %.
- Captures (raw, not committed): `docs/evidence/raw/gates/G8/editor-0.png`, `docs/evidence/raw/gates/G8/editor-1.png`, `docs/evidence/raw/gates/G8/editor-2.png`, `docs/evidence/raw/gates/G8/test-drive.png`, `docs/evidence/raw/gates/G8/solo.png`, `docs/evidence/raw/gates/G8/pause.png`, `docs/evidence/raw/gates/G8/editor-strict-0.png`, `docs/evidence/raw/gates/G8/editor-strict-1.png`, `docs/evidence/raw/gates/G8/editor-strict-2.png`
- Previews: `docs/evidence/gates/G8/editor-0.jpg`, `docs/evidence/gates/G8/editor-1.jpg`

```json
{
 "contexts": {
  "editor": true,
  "test-drive": true,
  "solo": true,
  "pause": false,
  "editor-strict": true,
  "replay": false,
  "render-scale-50": false,
  "render-scale-200": false,
  "aa-on": false
 },
 "notTested": [
  "pause",
  "replay",
  "render-scale-50",
  "render-scale-200",
  "aa-on"
 ]
}
```

## G8: PASS (Observed)

*Is the scene depth read at Present this frame's finished main-view depth, in every context?*

> **Correction (2026-11-21, final review):** this run's solo-play context loaded `Campaign-Summer2026-02.Map.Gbx`. That is an
> official campaign map, which breaks Max's rule: never automate on campaign, Training or TOTD maps or on copies of them,
> because a copy keeps the official UID and can submit leaderboard times. The solo row below is withdrawn, and
> `tests/live/gates.py` no longer has a campaign default. Solo play and pause now run only on an Openplanet School mode map
> named by `DRAW3D_SOLO_SCHOOL_MAP`, and are recorded NOT TESTED when none is configured. The editor, editor-strict
> and test-drive contexts carry the verdict.

- editor: world available True (reason 'None'), state 1, depth 1920x1058 fmt 19, cut-edge medians over 3 stills L +0.11 / R -0.11 px (budget ≤ 1.0 px; the detector's own residual is ~±0.5 px, the probe's calibrated colour-vs-depth comparison measured 0.0-0.6 px) → OK
- test-drive: world available True (reason 'None'), state 1, depth 1920x1058, car-anchored box drawn 7309 px → OK
- solo (Race): world available True (reason 'None'), state 1, depth 1920x1058 → OK
- pause: paused False (ControlPause's programmatic menu does not freeze the clocks in this build — the tool's UNPROVEN-live item, observed false); with the menu up the layer stayed available True, state 1
- editor-strict: world available True (reason 'None'), state 1, depth 1920x1058 fmt 19, cut-edge medians over 3 stills L +0.11 / R -0.11 px (budget ≤ 1.0 px; the detector's own residual is ~±0.5 px, the probe's calibrated colour-vs-depth comparison measured 0.0-0.6 px) → OK
- replay: NOT TESTED — the lease exposes no replay loader (tm-control-mcp has no replay tool)
- render scale 50 %/200 % and AA on: NOT TESTED — the lease exposes no programmatic path to the game's render-scale/AA settings (tm-control-mcp's display tool covers bloom only; the video settings live in the profile Gbx). The strict metric is measured at 100 %.
- Captures (raw, not committed): `docs/evidence/raw/gates/G8/editor-0.png`, `docs/evidence/raw/gates/G8/editor-1.png`, `docs/evidence/raw/gates/G8/editor-2.png`, `docs/evidence/raw/gates/G8/test-drive.png`, `docs/evidence/raw/gates/G8/solo.png`, `docs/evidence/raw/gates/G8/pause.png`, `docs/evidence/raw/gates/G8/editor-strict-0.png`, `docs/evidence/raw/gates/G8/editor-strict-1.png`, `docs/evidence/raw/gates/G8/editor-strict-2.png`
- Previews: `docs/evidence/gates/G8/editor-0.jpg`, `docs/evidence/gates/G8/editor-1.jpg`

```json
{
 "contexts": {
  "editor": true,
  "test-drive": true,
  "solo": true,
  "pause": false,
  "editor-strict": true,
  "replay": false,
  "render-scale-50": false,
  "render-scale-200": false,
  "aa-on": false
 },
 "notTested": [
  "pause",
  "replay",
  "render-scale-50",
  "render-scale-200",
  "aa-on"
 ]
}
```

## G9: FAIL (Observed)

*Is world occlusion frame-aligned under motion?*

- still 00: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 01: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 02: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 03: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 04: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 05: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 06: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 07: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 08: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 09: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 10: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 11: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- (a) still: {'n': 12, 'medianPx': 0.0, 'p95Px': 0.0, 'maxPx': 0.0} (budget ≤ 1 px max) → OK
- (orbit-90): moving None, still None, slope None (stale depth: slope ~1), world shifts up to None px/frame → FAIL
- (pan-60): moving None, still None, slope None (stale depth: slope ~1), world shifts up to None px/frame → FAIL
- Captures (raw, not committed): `docs/evidence/raw/gates/G9/still-00.png`, `docs/evidence/raw/gates/G9/still-01.png`, `docs/evidence/raw/gates/G9/still-02.png`, `docs/evidence/raw/gates/G9/still-03.png`, `docs/evidence/raw/gates/G9/still-04.png`, `docs/evidence/raw/gates/G9/still-05.png`, `docs/evidence/raw/gates/G9/still-06.png`, `docs/evidence/raw/gates/G9/still-07.png`, `docs/evidence/raw/gates/G9/still-08.png`, `docs/evidence/raw/gates/G9/still-09.png`, `docs/evidence/raw/gates/G9/still-10.png`, `docs/evidence/raw/gates/G9/still-11.png`
- Previews: `docs/evidence/gates/G9/still-00.jpg`

```json
{
 "still": {
  "n": 12,
  "medianPx": 0.0,
  "p95Px": 0.0,
  "maxPx": 0.0
 },
 "orbit-90": null,
 "pan-60": null
}
```

## G9: FAIL (Observed)

*Is world occlusion frame-aligned under motion?*

- still 00: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 01: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 02: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 03: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 04: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 05: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 06: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 07: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 08: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 09: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 10: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 11: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- (a) still: {'n': 12, 'medianPx': 0.0, 'p95Px': 0.0, 'maxPx': 0.0} (budget ≤ 1 px max) → OK
- (orbit-90): moving {'n': 0}, still {'n': 46, 'medianPx': 1.0, 'p95Px': 1.49, 'maxPx': 1.55}, slope None (stale depth: slope ~1), world shifts up to None px/frame → FAIL
- (pan-60): moving {'n': 84, 'medianPx': 1.0, 'p95Px': 1.57, 'maxPx': 1.6}, still {'n': 290, 'medianPx': 1.0, 'p95Px': 1.57, 'maxPx': 1.6}, slope [0.004, 0.011] (stale depth: slope ~1), world shifts up to 25.5 px/frame → OK
- Captures (raw, not committed): `docs/evidence/raw/gates/G9/still-00.png`, `docs/evidence/raw/gates/G9/still-01.png`, `docs/evidence/raw/gates/G9/still-02.png`, `docs/evidence/raw/gates/G9/still-03.png`, `docs/evidence/raw/gates/G9/still-04.png`, `docs/evidence/raw/gates/G9/still-05.png`, `docs/evidence/raw/gates/G9/still-06.png`, `docs/evidence/raw/gates/G9/still-07.png`, `docs/evidence/raw/gates/G9/still-08.png`, `docs/evidence/raw/gates/G9/still-09.png`, `docs/evidence/raw/gates/G9/still-10.png`, `docs/evidence/raw/gates/G9/still-11.png`
- Previews: `docs/evidence/gates/G9/still-00.jpg`

```json
{
 "still": {
  "n": 12,
  "medianPx": 0.0,
  "p95Px": 0.0,
  "maxPx": 0.0
 },
 "orbit-90": {
  "n": 0
 },
 "pan-60": {
  "n": 84,
  "medianPx": 1.0,
  "p95Px": 1.57,
  "maxPx": 1.6
 }
}
```

## G9: PASS (Observed)

*Is world occlusion frame-aligned under motion?*

- still 00: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 01: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 02: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 03: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 04: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 05: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 06: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 07: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 08: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 09: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 10: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- still 11: offsets (-2.2737367544323206e-13, -3.410605131648481e-13)
- (a) still: {'n': 12, 'medianPx': 0.0, 'p95Px': 0.0, 'maxPx': 0.0} (budget ≤ 1 px max) → OK
- (orbit-90): moving {'n': 17, 'medianPx': 1.0, 'p95Px': 1.6, 'maxPx': 1.6}, still {'n': 227, 'medianPx': 0.55, 'p95Px': 1.6, 'maxPx': 1.6}, slope [-0.012, 0.025] (stale depth: slope ~1), world shifts up to 13.9 px/frame → OK
- (pan-60): moving {'n': 84, 'medianPx': 1.0, 'p95Px': 1.57, 'maxPx': 1.6}, still {'n': 285, 'medianPx': 1.0, 'p95Px': 1.57, 'maxPx': 1.6}, slope [-0.015, -0.002] (stale depth: slope ~1), world shifts up to 25.5 px/frame → OK
- (d) car clip: CORRECTION (recorded later the same day) — the "full throttle" description is wrong:
  CarControl.SetInput does not engage in the editor's test mode (active.input stays false; observed
  when A28 investigated the same path), so the car in car.mp4 is parked and the clip shows the ring
  from a static chase camera only. It was recorded, not asserted, and G9's verdict rests on the
  still/orbit/pan rows above; A28 covers the moving-mark-behind-occluder case properly (a follow
  sphere crossing behind the wall, 310 hidden frames, 4 reappears, 0 silhouette bleed).
- Captures (raw, not committed): `docs/evidence/raw/gates/G9/still-00.png`, `docs/evidence/raw/gates/G9/still-01.png`, `docs/evidence/raw/gates/G9/still-02.png`, `docs/evidence/raw/gates/G9/still-03.png`, `docs/evidence/raw/gates/G9/still-04.png`, `docs/evidence/raw/gates/G9/still-05.png`, `docs/evidence/raw/gates/G9/still-06.png`, `docs/evidence/raw/gates/G9/still-07.png`, `docs/evidence/raw/gates/G9/still-08.png`, `docs/evidence/raw/gates/G9/still-09.png`, `docs/evidence/raw/gates/G9/still-10.png`, `docs/evidence/raw/gates/G9/still-11.png`
- Previews: `docs/evidence/gates/G9/still-00.jpg`

```json
{
 "still": {
  "n": 12,
  "medianPx": 0.0,
  "p95Px": 0.0,
  "maxPx": 0.0
 },
 "orbit-90": {
  "n": 17,
  "medianPx": 1.0,
  "p95Px": 1.6,
  "maxPx": 1.6
 },
 "pan-60": {
  "n": 84,
  "medianPx": 1.0,
  "p95Px": 1.57,
  "maxPx": 1.6
 }
}
```

## G10: FAIL (Observed)

*Does the world layer coexist and survive the lifecycle?*

- lifecycle raised AssertionError('Draw3D.CreateScene: transport failure {\'id\': None, \'ok\': False, \'error\': "invalid input for Draw3D.CreateScene: missing required parameter \'layer\'", \'route\': \'call\', \'data\': None}')
- soak 25 s: world available True, worldSkipped 0 (base 0), framesDrawn 1002+
- soak 51 s: world available True, worldSkipped 0 (base 0), framesDrawn 2008+
- soak 76 s: world available True, worldSkipped 0 (base 0), framesDrawn 3014+
- soak 102 s: world available True, worldSkipped 0 (base 0), framesDrawn 4016+
- soak 127 s: world available True, worldSkipped 0 (base 0), framesDrawn 5012+
- soak 152 s: world available True, worldSkipped 0 (base 0), framesDrawn 6012+
- soak 178 s: world available True, worldSkipped 0 (base 0), framesDrawn 7010+
- soak 203 s: world available True, worldSkipped 0 (base 0), framesDrawn 8008+
- soak 229 s: world available True, worldSkipped 0 (base 0), framesDrawn 9006+
- soak 254 s: world available True, worldSkipped 0 (base 0), framesDrawn 10006+
- soak 280 s: world available True, worldSkipped 0 (base 0), framesDrawn 11006+
- soak 305 s: world available True, worldSkipped 0 (base 0), framesDrawn 12008+
- soak done: worldSkipped 0 (must stay 0), frames drawn +12016 → OK
- window resize / render-scale change: NOT TESTED — the lease display is fixed-size and the game's render-scale setting has no programmatic path (bloom-only display tool)

## G10: FAIL (Observed)

*Does the world layer coexist and survive the lifecycle?*

- lifecycle raised AssertionError('Draw3D.CreateScene: transport failure {\'id\': None, \'ok\': False, \'error\': "invalid input for Draw3D.CreateScene: missing required parameter \'layer\'", \'route\': \'call\', \'data\': None}')
- soak 25 s: world available True, worldSkipped 0 (base 0), framesDrawn 1002+
- soak 51 s: world available True, worldSkipped 0 (base 0), framesDrawn 2012+
- soak 76 s: world available True, worldSkipped 0 (base 0), framesDrawn 3020+
- soak 102 s: world available True, worldSkipped 0 (base 0), framesDrawn 4020+
- soak 127 s: world available True, worldSkipped 0 (base 0), framesDrawn 5026+
- soak 152 s: world available True, worldSkipped 0 (base 0), framesDrawn 6032+
- soak 178 s: world available True, worldSkipped 0 (base 0), framesDrawn 7036+
- soak 203 s: world available True, worldSkipped 0 (base 0), framesDrawn 8040+
- soak 229 s: world available True, worldSkipped 0 (base 0), framesDrawn 9040+
- soak 254 s: world available True, worldSkipped 0 (base 0), framesDrawn 10050+
- soak 280 s: world available True, worldSkipped 0 (base 0), framesDrawn 11056+
- soak 305 s: world available True, worldSkipped 0 (base 0), framesDrawn 12066+
- soak done: worldSkipped 0 (must stay 0), frames drawn +12074 → OK
- window resize / render-scale change: NOT TESTED — the lease display is fixed-size and the game's render-scale setting has no programmatic path (bloom-only display tool)

## G10: FAIL (Observed)

*Does the world layer coexist and survive the lifecycle?*

- baseline: world + overlay scenes live, native bound
- lifecycle raised AssertionError('timed out waiting for renderer.mode native: {"camera": {"available": true, "context": "editor"}, "native": {"presentNested": 0, "strokeSegs": 24, "msaa": 0, "overlayH": 0, "wrongThreadCalls": 0, "sceneDepthState": 0, "lastPacketBytes": 2624, "sceneDepthSamples": 0, "sceneDepthFormat": 0, "binds": 2, "sceneDepthChanges": 2, "worldSkipped": 0, "pinned": 1, "abiVersion": 65792, "drawOpportunities": 159734, "sceneDepthH": 0, "deviceLost": 0, "c')
- soak 25 s: world available True, worldSkipped 0 (base 0), framesDrawn 979+
- soak 51 s: world available True, worldSkipped 0 (base 0), framesDrawn 1989+
- soak 76 s: world available True, worldSkipped 0 (base 0), framesDrawn 2999+
- soak 102 s: world available True, worldSkipped 0 (base 0), framesDrawn 4011+
- soak 127 s: world available True, worldSkipped 0 (base 0), framesDrawn 5013+
- soak 153 s: world available True, worldSkipped 0 (base 0), framesDrawn 6021+
- soak 178 s: world available True, worldSkipped 0 (base 0), framesDrawn 7031+
- soak 203 s: world available True, worldSkipped 0 (base 0), framesDrawn 8043+
- soak 229 s: world available True, worldSkipped 0 (base 0), framesDrawn 9057+
- soak 254 s: world available True, worldSkipped 0 (base 0), framesDrawn 10065+
- soak 280 s: world available True, worldSkipped 0 (base 0), framesDrawn 11073+
- soak 305 s: world available True, worldSkipped 0 (base 0), framesDrawn 12083+
- soak done: worldSkipped 0 (must stay 0), frames drawn +12091 → OK
- window resize / render-scale change: NOT TESTED — the lease display is fixed-size and the game's render-scale setting has no programmatic path (bloom-only display tool)

## G10: PASS (Observed)

*Does the world layer coexist and survive the lifecycle?*

- baseline: world + overlay scenes live, native bound
- reload: alive True, world available True (reason 'None'), wrongThreadCalls 0, worldSkipped 0 → OK
- re-enabled: alive True, world available True (reason 'None'), wrongThreadCalls 0, worldSkipped 0 → OK
- disable: game alive while the plugin was off True, tools back on enable → OK
- soak 26 s: world available True, worldSkipped 0 (base 0), framesDrawn 1010+
- soak 51 s: world available True, worldSkipped 0 (base 0), framesDrawn 2020+
- soak 76 s: world available True, worldSkipped 0 (base 0), framesDrawn 3032+
- soak 102 s: world available True, worldSkipped 0 (base 0), framesDrawn 4038+
- soak 127 s: world available True, worldSkipped 0 (base 0), framesDrawn 5044+
- soak 153 s: world available True, worldSkipped 0 (base 0), framesDrawn 6050+
- soak 178 s: world available True, worldSkipped 0 (base 0), framesDrawn 7064+
- soak 204 s: world available True, worldSkipped 0 (base 0), framesDrawn 8074+
- soak 229 s: world available True, worldSkipped 0 (base 0), framesDrawn 9084+
- soak 254 s: world available True, worldSkipped 0 (base 0), framesDrawn 10090+
- soak 280 s: world available True, worldSkipped 0 (base 0), framesDrawn 11096+
- soak 305 s: world available True, worldSkipped 0 (base 0), framesDrawn 12106+
- soak done: worldSkipped 0 (must stay 0), frames drawn +12114 → OK
- window resize / render-scale change: NOT TESTED — the lease display is fixed-size and the game's render-scale setting has no programmatic path (bloom-only display tool)

## G10: PASS (Observed)

*Does the world layer coexist and survive the lifecycle?*

- baseline: world + overlay scenes live, native bound
- reload: alive True, world available True (reason 'None'), wrongThreadCalls 0, worldSkipped 0 → OK
- re-enabled: alive True, world available True (reason 'None'), wrongThreadCalls 0, worldSkipped 0 → OK
- disable: game alive while the plugin was off True, tools back on enable → OK
- soak 25 s: world available True, worldSkipped 0 (base 0), framesDrawn 1008+
- soak 51 s: world available True, worldSkipped 0 (base 0), framesDrawn 2016+
- soak 76 s: world available True, worldSkipped 0 (base 0), framesDrawn 3020+
- soak 102 s: world available True, worldSkipped 0 (base 0), framesDrawn 4028+
- soak 127 s: world available True, worldSkipped 0 (base 0), framesDrawn 5038+
- soak 152 s: world available True, worldSkipped 0 (base 0), framesDrawn 6048+
- soak 178 s: world available True, worldSkipped 0 (base 0), framesDrawn 7050+
- soak 203 s: world available True, worldSkipped 0 (base 0), framesDrawn 8052+
- soak 229 s: world available True, worldSkipped 0 (base 0), framesDrawn 9060+
- soak 254 s: world available True, worldSkipped 0 (base 0), framesDrawn 10070+
- soak 280 s: world available True, worldSkipped 0 (base 0), framesDrawn 11078+
- soak 305 s: world available True, worldSkipped 0 (base 0), framesDrawn 12084+
- soak done: worldSkipped 0 (must stay 0), frames drawn +12092 → OK
- window resize / render-scale change: NOT TESTED — the lease display is fixed-size and the game's render-scale setting has no programmatic path (bloom-only display tool)

## G6: FAIL (Observed)

*Can a .op install load its bundled DLL?*

- staged folder copy moved out of Plugins/ to g6-parked-folder-install (lease overlay only)
- installed tm-mcp-pack-3d.op (283736 bytes; bin entries: ['bin/', 'bin/draw3d_0101_3ff32e27.dll', 'bin/current.txt'])
- load: success True
- Status renderer {'world': {'depth': {'format': 0, 'samples': 0, 'h': 0, 'w': 0}, 'available': False, 'reason': 'not_native', 'overUi': True}, 'mode': 'vector', 'reason': 'dll_missing'}; build {'openplanet': '1.29.14', 'exe': '2026-02-02_17_51', 'profile': '2026-02-02_17_51'}; images []

```json
{
 "status": {
  "camera": {
   "available": true,
   "context": "editor"
  },
  "native": {},
  "sceneLayers": {
   "overlay": 1
  },
  "build": {
   "openplanet": "1.29.14",
   "exe": "2026-02-02_17_51",
   "profile": "2026-02-02_17_51"
  },
  "warnings": [
   "EppFxDev is loaded; both draw onto the same frame and their draw order is not guaranteed."
  ],
  "capture": {
   "nativeScreenshot": false,
   "recommended": "window grab",
   "note": "The game's TakeScreenshot does not include these marks; capture the window instead (see Draw3D.Status capture). layer is required. \"world\": hidden behind blocks and terrain; native renderer only, skipped (not x-ray) otherwise. \"overlay\": always on top, every renderer. Both draw over the game's UI in v1."
  },
  "mapEpoch": 1,
  "expired": 0,
  "frame": {
   "renderUs": 108,
   "evalMeanUs": 210.425,
   "publishUs": 93,
   "evalUs": 224,
   "gameFrame": 241625,
   "budgetSkipped": 0,
   "renderMeanUs": 114.158,
   "publishMeanUs": 73.2621
  },
  "layers": {
   "world": {
    "depth": {
     "format": 0,
     "samples": 0,
     "h": 0,
     "w": 0
    },
    "available": false,
    "reason": "not_native",
    "overUi": true
   },
   "overlay": {
    "available": true
   }
  },
  "pack": {
   "id": "Draw3D",
   "registered": true,
   "generation": "29"
  },
  "scenes": {
   "mcp": 1
  },
  "images": [],
  "renderer": {
   "world": {
    "depth": {
     "format": 0,
     "samples": 0,
     "h": 0,
     "w": 0
    },
    "available": false,
    "reason": "not_native",
    "overUi": true
   },
   "mode": "vector",
   "reason": "dll_missing"
  }
 }
}
```

Probe (one, per the fail protocol): the Openplanet log shows the zip plugin itself loaded cleanly —
`Loaded zipped plugin 'tm-mcp-pack-3d' (version 0.1.0)`, then `Draw3D 0.1.0 ready` and
`Draw3D: registered pack Draw3D (generation 29)` — with NO DLL-load error line anywhere after it;
Status alone reports dll_missing. The AS sources compile from `tm-mcp-pack-3d.op/:/...` (the zip),
so the plugin's folder path does not exist on disk and the loader's `bin/<dll>` resolution finds
nothing — LoadLibrary cannot open a DLL inside a zip. The .op's bin/ layout itself is correct
(info.toml at zip root, bin/draw3d_0101_3ff32e27.dll + bin/current.txt, no D3_DebugTexture bytes
in the release DLL).

- fallback per spec 08 remains: folder installs only (documented). A .op install would need the
  loader to extract the DLL to disk (or resolve a zip-relative path) before binding.
- restore after the run: .op removed from Plugins/, parked folder install moved back, ./build.sh dev
  restaged the DEV build (generation 30), the in-game suite ran 238 passed 0 failed, and
  renderer.mode returned to native with a scene live. The lease overlay is exactly as before the gate.

## G6: PASS (Observed, R98)

*Can a .op install load its bundled DLL?*

- R98 fix: the loader extracts the content-addressed DLL from the zip into the plugin's own storage
  folder (`IO::FileSource` read -> `<target>.tmp` write -> size check -> move; an existing target is
  never overwritten — the hashed name means "exists" = "same bytes") and `Import::GetLibrary`s it from
  there. Folder installs unchanged. Every failure is `dll_missing` with a specific log line; the
  loader never throws and uses no Dev:: memory. DEV suite: 5 new seam tests (extract-to-storage,
  existing-target-not-rewritten, bad name, size mismatch, unreadable listing) + a folder regression
  test — 244/0.
- Decisive run (lease l5-1795226064): release-check archive `tm-mcp-pack-3d.op` (286834 bytes,
  bin/draw3d_0101_3ff32e27.dll + bin/current.txt) installed as a zip and loaded —
  `Loaded zipped plugin 'tm-mcp-pack-3d-zip' (version 0.1.0)` →
  `Draw3D: loaded C:/users/steamuser/OpenplanetNext/PluginStorage/tm-mcp-pack-3d-zip/bin/draw3d_0101_3ff32e27.dll (ABI 0x00010100)`
  (the extraction path, tmp promoted, no .tmp left; the extracted file's sha256 prefix matches its
  name: 3ff32e27) → `Draw3D: native renderer bound (build 2026-02-02_17_51)`; Status
  `renderer.mode native`; a magenta sphere mark drawn and settled-captured
  (raw/gates/G6/op-native.png, preview gates/G6/op-native.jpg).
- **Lease workaround, disclosed**: the same-id `tm-mcp-pack-3d.op` cannot load on THIS lease — the
  instance overlay (fuse-overlayfs, lowerdir = the primary's compatdata) permanently contributes the
  primary's `Plugins/tm-mcp-pack-3d` FOLDER, which Openplanet's by-id load prefers over any same-id
  .op (observed: `Unable to load plugin 'tm-mcp-pack-3d' because "info.toml" is missing` after the
  lease's own staged folder was parked away). Hiding it needs an overlay whiteout, which only the
  lease tooling's privileged helper creates (see `.tm-control-mcp-stage`); the primary itself is
  untouchable by rule. The decisive run therefore installed the byte-identical archive under the id
  `tm-mcp-pack-3d-zip` — the mechanism under test (zip install -> extraction -> native) is unchanged.
- **Lease state after this gate (fuse-overlayfs cache bug, disclosed)**: parking the folder install
  poisoned the kernel/fuse dentry for `Plugins/tm-mcp-pack-3d` on this overlay (readdir hides it,
  every path operation inside it returns ENOENT, even daemon-mediated rmdir; fresh names work). A
  folder install cannot be staged on this lease any more. The lease now runs the DEV build as a zip
  install too (`tm-mcp-pack-3d-dev.op`, same extraction path): the in-game suite runs green from it —
  244 passed, 0 failed — and the renderer binds native with a scene live. A fresh lease heals the
  folder path.
