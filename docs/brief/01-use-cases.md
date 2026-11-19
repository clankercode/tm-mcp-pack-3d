# 01: Use cases and demo recipes

Each recipe says what it shows, which objects it uses, and anything special it needs. Recipes marked
**v1** can be built entirely from v1 primitives. The rest need items from
[04-ideas-backlog.md](04-ideas-backlog.md). Every v1 recipe here is also a `Draw3D.Demo` name (spec
[05-tools.md](../spec/05-tools.md)) and doubles as a live acceptance fixture.

## The requested basics

### R1. Region focus (`demo: region`) · v1

*"Look at this area."* A translucent box over a block cluster, outlined in the accent colour, with a
pulsing ground ring at its entrance and a callout leading to the upper-left third of the screen.

Objects: `box` (fill + outline), `ring` (pulse), `callout` (anchor: box top centre).

### R2. Route trace (`demo: route`) · v1

*"This is the line to take."* A smooth path through six waypoints. Thin screen-width core, soft halo,
scrolling chevron dashes to show direction, arrowhead at the end. A second, thicker `tube` style variant
traces the same route in metres for a ground-level shot; tubes take plain `dash` dashes, not chevrons.

Objects: `path` (`smooth:"catmull"`, `stroke.style:"screen"`, `dash.kind:"chevron"`, `endCap:"arrow"`), or the
same path with `stroke.style:"tube"` and `dash.kind:"dash"`.

### R3. Ball along the path (`demo: tour`) · v1

*"Watch it go."* The canonical example: route plus a ball travelling it at constant speed (arc length,
not waypoint index), looping. A callout rides the ball. For a still at 60%, the agent pauses
(`Draw3D.SetPlayback {"scene":"demo-tour","action":"pause"}`) and then seeks
(`{"scene":"demo-tour","action":"seek","t":0.6}`). A seek never changes the play state. When the user
has *Reduce motion* on, the ball steps in quarters, so an exact 60% still first sets
`ApplyScene {"scene":"demo-tour","set":{"motion":"normal"}}`; every write output reports `motion`.

Objects: `path`, `sphere` (`follow`), `callout` (anchor: the sphere).

### R4. Annotation leader (`demo: callout`) · v1

*"This thing, here."* A world point joined by a leader to a label pinned at a normalised screen position
(`target.screen`). When the point leaves the screen, the pinned label stays and the leader hides by
default. With `offscreen:"pin"`, a small edge chip with an arrow points toward the target instead. The full
display table is in the spec (`05-tools.md` § Callout display).

## More creative (still v1 primitives)

### R5. Progressive reveal

A path draws itself from start to end over 3 s (`reveal: {durationSec: 3}`), with the ball riding the
reveal front. Good for "first you go here, then here".

### R6. Before / after

Two boxes: one `bad` (red, dashed outline) where an item used to be, one `good` (green, solid) where it is
now. A path with an arrowhead links them, and a callout reads "moved 32 m". Colour is never the only cue:
the outlines differ in dash pattern.

### R7. Measurement

Two small spheres and a straight path between them. A callout at the midpoint shows the distance computed
by the agent (`Draw3D.SamplePath` returns the length). Small `ring` ticks every 10 m along the path
(positions from `SamplePath` with `spacingM: 10`) make the scale readable.

### R8. Checkpoint tour

Pulsing rings at each checkpoint, a path linking them in order, and a ball touring them in `pingpong` mode,
with numbered callouts. A single call creates the scene; the agent then changes only the camera.

### R9. Car follow

A ring anchored to the viewed car (`anchor: {car:"viewed"}`), plus a callout following it. The callout
label is updated by `ApplyScene` from the agent's own measurements (for example "wet wheels: 4/4"). The
agent decides the update rate; v1 does not bind live data into labels.

### R10. Coverage map

Twenty translucent boxes, coloured by a value range (`good` → `bad`) to show, say, which sectors a test
covered. This also tests the object budget and sorting (overlapping translucent boxes still read
clearly).

## Composed by other plugins (exports only)

See [03-composition.md](03-composition.md): 3D bar graph over map sectors, `AnnotationBoxed`, and route
race (two balls on two paths with a winner callout).

## Agent workflow

1. `Draw3D.Status`: is the renderer ready, and in which mode (native or vector fallback)? What is the
   camera context? (`Draw3D.Demo` builds a working example in front of the camera and returns the exact
   input it used, to copy and adapt.)
2. `Draw3D.CreateScene` with the objects, a `ttlSec` (default 600), and optionally `startPaused`.
3. Frame the shot: pass `Draw3D.Inspect`'s `suggestedView` to `Visual.LookAt` unchanged, or frame it
   by hand.
4. `Draw3D.Inspect {scene}`: which objects are on screen, behind the camera, or too small, with screen
   bounding boxes and each callout's display state. This lets the agent check the framing before taking a
   capture.
5. Capture with the host window grab (see the capture note in the spec,
   [08-validation.md](../spec/08-validation.md)). The game's native `TakeScreenshot` **does not** include
   this pack's drawings.
6. `Draw3D.CloseScene`, or let the time-to-live expire.
