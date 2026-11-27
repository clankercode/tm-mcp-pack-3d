# World-layer routes just above a road (2026-11-27, lease l6-1795739763, School #01 editor)

Reported by tm-map-pack-presentations. In the tutorial cut (`out/demo/tutorial-v2-1123-0756.mp4`,
3:26.7–3:27.2), a world-layer route drawn as one 256 m segment with an arrow end cap lost the far half of
its core while the camera swung to look along it. The arrow tip stayed visible. Their next films lower every
route to 0.6 m above the road.

## What was wrong, and the fixes that held

1. **Arrow-cap depth (`f64c4fb`).** The core quad ends at the arrow's base, but that vertex and the arrow's
   base corners were built at the tip's depth. On a long receding segment the core read metres to tens of
   metres too far away. The world test then hid it against the deck under it, and the private depth put it
   behind its own halo. Fixed: depth, w and s come from the vertex's screen fraction along the segment. An
   arrow longer than its segment on screen is cut at the segment's other end (Codex review): the part over
   the segment follows it, and the overhang takes that end's values, all of it for a point-projected segment.
2. **A halo over its own core.** Halo, core and chevrons lie on one depth surface. With the game's near plane
   (0.05 m) a long, thin segment's depth near 1 rounds across a few D24 steps, so exact ties broke both ways
   (the halo striped through the core). On a multi-span route seen end-on, the halo's wider join discs and
   arrow overhang lay over the core of the spans behind, metres nearer (`before-17pt`: `33aada` along the
   whole core). Fixed by stencil, not depth: just before a halo layer, the pass replays its core layer's
   records into the stencil only (colour off, `LESS_EQUAL`, no depth write, `ALWAYS` → the halo's ref). The
   replay reproduces the core's depth codes exactly, and the halo's single coverage then skips every sample
   the core owns. Opaque cores also draw without single coverage now: under it, the first of overlapping core
   primitives (a far span's disc) blocked a nearer body and left the core's depth too deep.
3. **Chevron ties.** Opaque cores' chevrons are pulled 4 D24 steps nearer (1 for blended), about 0.19 m at
   200 m.

## Tried and dropped

- **Centreline world test (`f10a2f0`).** Testing a stroke at its centreline point kept the full width side-on
  just above a road, but cut occluders in blocks across the width: under the start-block arch, rectangles
  where the post crosses the centre, and a chevron there vanished whole (user report,
  `arch-before-centreline-final.jpg`, middle column). No allowance based on distance from the line is right at
  every camera angle (design review: at a grazing angle a lower edge 0.75 m below the line meets the road
  about 14 m nearer). Strokes are tested per fragment again, chevron wings included.
- **Halo depth push and depth extensions.** A 4-step push on every blended stroke hid translucent cores and
  rings near solids and anything past about 40 km (Codex round 1). Extending the halo's rim depth at its
  vertices made a wider halo nearer than its core when the vertices clamped (round 2). Doing it per pixel with
  `SV_Depth` broadcast the pixel centre's depth to all MSAA samples (round 3). The stencil replay replaces all
  of them.

## Lift

Per-fragment testing is honest occlusion, so a route lifted less than about one half-width above a surface,
seen side-on, loses the part of its width that lies below that surface's silhouette. At 200 m
(`sideon-lift-0.6-1.0-1.5.jpg`):
- 0.6 m: the 7 px core is whole, but the halo's lower rim and the chevrons' lower wings are cut;
- 1.0 m: the chevrons' lower wing tips are slightly trimmed in the 12° view;
- 1.5 m: core, halo and chevrons whole in both views.

## Native tests (llvmpipe)

Each failed with its fix reverted:
- `world_arrow_core_depth_on_receding_segment`: 72 of 148 core px drawn and the arrow hidden before
  `f64c4fb`;
- `short_arrow_follows_its_segment`: end, start and both arrows over a game surface and over a Draw3D solid;
  a point-projected segment (its start arrow sampled on its own side, with a control);
- `world_stroke_tested_per_fragment`: a nearer surface over the lower rows cuts those rows and the wing over
  them; the rows above and the other wing still draw;
- `world_occluder_cuts_along_its_silhouette`: a diagonal occluder; the centreline shader drew 9 of 48 px behind
  it and hid 9 of 240 beside it;
- `path_layers_hold_order_at_distance` (200 m to 2 km, both directions), `path_joins_hold_order_end_on` (15
  spans end-on with and without an arrow; single 4 px spans with end arrows, start arrows and round caps):
  without the replay 240/260, 141/265, 134/265 and 30/48 core px darkened;
- `stroke_msaa_depth_per_sample`: opaque and translucent strokes in front of a sloped solid keep every interior
  pixel;
- `blended_strokes_keep_their_depth`: a translucent core, chevron and ring 15 m in front of a solid at 2 km; a
  translucent path sharing only its first span with an opaque one; a halo at 45 km.

Gates:
- release `draw3d_0101_301eb04f.dll`: unit 35, packet 1227, lifecheck 802 (the 4 DEV-only skips HEAD has),
  real-device 16, loadcheck 47, render 907;
- DEV `draw3d_0101_074e8357.dll`: unit 35, lifecheck 1144, loadcheck 49, render 1528.
- The llvmpipe gates compile with Wine's d3dcompiler, which is more lenient than the one under DXVK in the
  game (a variable named `line` passed there and failed in the game). Only the live bind proves the shader
  compiles for the game.

## Live (DXVK, l6, `tests/live/world_route_lift.py`)

Setup: the route is `--lift` metres (default 0.6) above the School #01 start straight (road y 42.02, read by
the DEV picker), 64 m long, 7 px wide, chevrons 8/6, a halo and an arrow end; the camera at 200 m. Caution:
the view names are swapped. `side-*` grabs (hAngle 90) look along the route, end-on; `along-*` grabs
(hAngle 0) are side-on.

Runs (raw PNGs kept out of git; JPEG previews and per-grab JSON committed):
- `before`, `before-17pt`: `draw3d_0101_2615feff` (538e577 sources);
- `after`, `after-17pt`: arrow-cap and centreline fixes (`draw3d_0101_2c3bb125`);
- `after2`, `after2-17pt`: f10a2f0 (`draw3d_0101_f47e4d3a`);
- `final`, `final-17pt`, `final-lift1.0`, `final-lift1.5`: the shipped design (`draw3d_0101_074e8357`),
  native from the first grab, 273 DEV self-checks passed and none failed on that load.

Observed:
- End-on: `before` `33aada` (halo over core) on the single segment's far half and the whole 17-point core;
  `final`, `final-17pt`: `3dc8ff` at every sample up to the arrow (`final-before-vs-after.jpg`).
- Side-on: no halo striping; under the arch the route and the chevron are cut along the arch's diagonal
  (`arch-before-centreline-final.jpg`); the remaining gaps are where the route passes behind the curve's
  border barrier, real geometry.
