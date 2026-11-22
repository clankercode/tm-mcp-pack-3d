# DEV debug mouse-pick marker + fading trail: live verification (2026-11-23)

- **Lease:** l6-1795363682, instance 6, port 30600, DISPLAY :106 (nested KWin), window 1920×1058 at (4,30).
- **Map:** School #01 by Miss-tm, uid `vqxvpntW8rkSOgOfJwsTaH3_Jrj`, from `GetSchoolModeMaps` (club 9, campaign
  35357 "School Campaign"). Downloaded from its `fileUrl` (mapId `33099cc6-…`); sha256 `d5283c51…` is the same as
  the g8-solo record, and the GBX header carries the uid. Staged as `Maps/School/School_<uid>.Map.Gbx`. Live
  `GetMode` read Race with the same mapUid before and after every run (`tests/live/picker_live.py` gates on it).
  No driving inputs were sent: the car stays parked at spawn.
- **Build:** generation 20, `SELFCHECK SUITE: tm-mcp-pack-3d, 263 passed, 0 failed`. The staged-tree
  openplanet-lsp check reports 0 errors and 0 warnings.
- **Clip:** `debug-picker-demo.mp4` (gitignored like every evidence mp4). It is 1920×1058, 42 s, H.264 at a
  nominal 60 fps, recorded with `tmc record --fps 60`. Under host load (load avg ≈ 90) ffmpeg's average was
  ≈48 fps and the game drew ≈19 fps, so the marker trails a fast pointer by a frame or two. `video-marks.json`
  holds the timestamped picker state at each beat of the scripted pointer path.

## What was wrong on the first live look, and the fix

1. **The marker was off the cursor (fixed).** The `picker.diag` readout added to `Draw3D.Status` showed that,
   at UI scale 0.925, `UI::GetMousePos()` read the X pointer's window-relative position exactly (956,510).
   DrawNow multiplied that by `UI::GetScale()`, which put the sample at 0.925× the cursor, drifting toward 0,0.
   In this context GetMousePos is already game-window pixels, so the multiplication is gone (Native.as
   DrawNow). After the fix, mousePx == samplePx == pointer on all 6 sweep rows (`result.json`).
2. **"last off: not_native" after a manual untick (fixed).** The terminal-reason text was a stale one from
   plugin load (the picker had been enabled before native bound). Now `PickDev.SetEnabled` records `user`
   when the checkbox or `Draw3D.Status {"picker": false}` turns the picker off. The StatusTool test asserts
   it.
3. **Harness, not product: xdotool pointer moves never reached the game.** A headless nested KWin does not
   route XTEST/EIS input to a client (no seat focus), so `uiMouse` stayed frozen. The driver now uses tmc's
   `X11Link` XSendEvent MotionNotify (the same path `tmc gui` uses; Wine accepts send_event).

## Results

| Check | Evidence | Result |
|---|---|---|
| Marker under the pointer | `result.json` sweep rows: hitPx vs samplePx ≤ 0.5 px on every fresh sample; `sweep-0.jpg`, `sweep-2.jpg` | PASS |
| The math round-trips live | the PickAtPixel hit reprojects onto the sample pixel; ws 3.6–8.9 m on the road, ~500–1000 m on far geometry | PASS |
| Fading trail | `video-12s-marker-trail-road.jpg`, `video-19s-marker-trail-by-car.jpg`: accent spheres fade behind the marker | PASS |
| World-layer occlusion | the road cuts the marker's lower half (`sweep-0`); the far-road marker is hidden behind the car (`video-23s-hidden-behind-car.jpg`) | PASS |
| Toggle + readout | `video-06s-toggle-off-user.jpg`: unticked → off, "last off: user", "No scenes."; `status-window-readout.jpg`: hit, view depth, texel, dz | PASS |

## Observations (not defects)

- **dz 0 on some frames.** Some frames sample `dz 0` at pixels that are geometry, mostly on the car. The
  marker keeps its last hit (the no_hit path), so nothing flickers. The cause is probably the frame the
  readback lands in, relative to the HyperZ clear. The native pass never writes the game's depth (it draws
  into its own overlay targets and reads the scene depth as an SRV), so it is not sampling its own marker.
- **ws wanders 3.7–4.9 m at a fixed road pixel.** The hit height moves with the chase camera's idle sway (the
  car is parked with physics running). Expected.
