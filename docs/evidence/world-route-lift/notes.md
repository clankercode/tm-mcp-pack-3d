# World-layer routes just above a road (2026-11-27, lease l6-1795739763, School #01 editor)

Reported by tm-map-pack-presentations. In the tutorial cut (`out/demo/tutorial-v2-1123-0756.mp4`,
3:26.7–3:27.2), a world-layer route drawn as one 256 m segment with an arrow end cap lost the far half of
its core while the camera swung to look along it. The arrow tip stayed visible. Their next films lower every
route to 0.6 m above the road.

## Three defects, one shader

1. **Arrow-cap depth (`f64c4fb`).** The core quad ends at the arrow's base, but that vertex and the arrow's
   base corners were built at the tip's depth. On a long receding segment the core read metres to tens of
   metres too far away. The world test then hid it against the deck under it, and the private depth put it
   behind its own halo. Fixed: depth, w and s come from the vertex's screen fraction along the segment.
2. **World test per pixel on a ribbon.** A screen-width stroke is a line drawn wide. Side-on, just above a
   surface, the rays through its lower edge meet the surface in front of the line, so the lower edge, the
   halo and the lower chevron wing were cut. At 200 m a 7 px core's half-width is about 0.75 m. Fixed:
   strokes are tested at their centreline point, and a chevron at its tip (`testPt`).
3. **Path layer depth ties.** Halo, core and chevrons lie on one depth surface. With the game's near plane
   (0.05 m), rounding of a long, thin segment's depth near 1 spans a few D24 steps, so exact ties broke both
   ways: the halo showed through the core and the core through its chevrons. Defect 1's error had biased
   these ties the right way on the reported route. Fixed: blended strokes are pushed back by 4 D24 steps and
   chevrons pulled forward by 4 steps (about 0.19 m at 200 m).

## Native tests (llvmpipe)

- `world_arrow_core_depth_on_receding_segment`: before the fix, 72 of 148 core pixels were drawn and the
  arrow base and tip were hidden.
- `world_stroke_tested_at_centreline`: before the fix, the lower edge drew 0 of 84 pixels.
- `path_layers_hold_order_at_distance`, at 200, 600 and 2000 m in both directions:
  - the pre-fix shader failed at every distance (up to 260/260 core pixels darkened, 12 of 32 arm pixels
    shown);
  - the arrow-fixed shader without the margin failed 215 → 200 m (240/260) and 2 km (30/32);
  - with the margin, everything passes. 2 steps already pass on llvmpipe; 4 are shipped for other GPUs.
- Final gates:
  - release `draw3d_0101_8efd38c8.dll`: unit 35, packet 1227, lifecheck 784 (the 4 DEV-only debug-texture
    skips HEAD also has), real-device 16, loadcheck 47, render 800;
  - DEV `draw3d_0101_f47e4d3a.dll`: unit 35, lifecheck 1126, loadcheck 49, render 1421.

## Live (DXVK, l6, `tests/live/world_route_lift.py`)

Setup:
- the route is 0.6 m above the School #01 start straight (the road is at y 42.02, read by the DEV picker);
- 64 m long, 7 px wide, with chevrons 8/6, a halo and an arrow end;
- the camera is at 200 m;
- caution: the view names are swapped. `side-*` grabs (hAngle 90) look along the route, end-on. `along-*`
  grabs (hAngle 0) are side-on.

Runs:
- `before`, `before-17pt`: the pre-fix DEV DLL `draw3d_0101_2615feff` (538e577 sources).
- `after`, `after-17pt`: arrow-cap and centreline fixes, no layer margin (`draw3d_0101_2c3bb125`).
- `after2`, `after2-17pt`: all three fixes (`draw3d_0101_f47e4d3a`).

Observed:
- **End-on, before:** the core reads `33aada` (halo-darkened) along its whole length instead of `3dc8ff`. It
  is behind its own halo (defect 1). After the fixes it is `3dc8ff` throughout (`final-endon-and-arrow.jpg`).
- **Side-on, single segment:**
  - `after`: halo stripes through the core and core stripes through the last chevron (defect 3,
    `ab-before-vs-arrowfix.jpg`, right column);
  - `after2`: clean, with the full width, whole chevrons and the arrow.
- **Side-on, 17 points:** `after2` is the same as the single segment. The core has a gap where the route
  passes behind the first curve's border barrier. That gap is real geometry, cut across the full width.

Raw PNG grabs are kept out of git (25 MB); the JPEG previews and per-grab JSON records are committed.
