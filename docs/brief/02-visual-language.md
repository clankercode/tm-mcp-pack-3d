# 02: Visual language

Defaults matter more than options: most agents will pass only geometry and a colour name. These are the
starting defaults. Every value marked *(tune)* must be confirmed against window captures in three settings
(bright stadium daylight, night or dark map, and the snow/grass mix) before release. The spec's acceptance
matrix (`08-validation.md`) includes that check.

## Palette

Agents pass a **named colour** or an sRGB hex string (`"#FFB020"`, `"#FFB02080"`). The pack converts to the
renderer's colour space. Named colours:

| Name | Hex | Typical meaning | Paired pattern |
|---|---|---|---|
| `accent` (default) | `#FFB020` amber | the subject | solid |
| `info` | `#3CC8FF` cyan | neutral region | solid |
| `good` | `#36D399` green | correct / after | solid |
| `bad` | `#FF5470` red | wrong / before | dashed |
| `focus` | `#E879F9` magenta | the one thing to look at | solid, thicker |
| `neutral` | `#F2F4F8` off-white | scaffolding, ticks | thin |

Amber, cyan and magenta stand out against grey asphalt, blue sky and green grass. Paths and box outlines
never depend on colour alone: `bad` is dashed by default, `focus` is thicker and `neutral` thinner (exact
rules: spec `05-tools.md` § Colour-paired defaults). Rings and spheres have no pattern in v1, so pair a
`bad`/`good` ring or ball with a callout.

## Shapes

| Object | Default look *(tune)* |
|---|---|
| `box` | Fill at alpha 0.16; outline 2.5 px at alpha 0.95 in the same hue; faces rendered front shell only, so the box reads as a volume rather than a lattice. |
| `path`, `screen` style | 4 px core at full alpha plus a 10 px halo at alpha 0.30; round joins; caps per object. |
| `path`, `tube` style | Diameter in metres (default 0.6 m); flat-shaded with a simple fixed light so it reads as a 3D tube. |
| `sphere` | Radius 0.6 m; shaded with the same fixed light; 2 px outline for contrast. Never smaller than 4 px on screen (`minRadiusPx`), so a distant ball stays visible next to its route. |
| `ring` | Lies on a plane (default: horizontal), 2 m radius, 3 px stroke. `pulse` grows from 0.5× to 1.5× radius and fades over 1.2 s. |
| arrowhead | Triangle with a base 3× the path width and a height 2.6× the path width, its tip on the path end, aligned to the path tangent. |
| dashes | 2 m on, 1.5 m off, scrolling at 2 m/s along the path direction. `chevron` dashes draw a `>` in each "on" interval. `speedMps: 0` makes them static. |

Sizes in `px` are **reference pixels** against a 1080 px-high frame. They scale with resolution, so a
capture at 4K looks like a capture at 1080p.

## Callouts

- Label: white text on a rounded pill, rgba(12,14,18,0.82), so contrast is at least 4.5:1 on any background.
  A 3 px accent bar runs along the left edge. Text size is 22 px reference (14–40 px allowed). Text wraps at
  32 characters, and a label has at most 4 lines.
- Leader: 2 px accent line over a 1 px dark outline, ending in a 4 px dot at the anchor.
- Placement: `target.screen` is a normalised `[x, y]` point (0..1, origin top-left), clamped inside a 4%
  safe margin. With `"auto"`, the label sits 72 px from the anchor, trying NE, NW, SE and then SW, and
  keeps the first that fits on screen. A choice is kept until it stops fitting, so labels don't jitter.
- Fade in and out over 150 ms.
- The exact display and layout rules are normative in the spec (`05-tools.md` § Callout display).

## Off-screen and occlusion behaviour

| State | World geometry | Callout |
|---|---|---|
| On screen | drawn | leader + label |
| Off screen, in front of the camera | not drawn (clipped) | `offscreen:"hide"` (default): a label pinned with `target.screen` stays and its leader hides; an `"auto"` or offset label hides. `"pin"` shows an edge chip with an arrow toward the target and the label's first line. |
| Behind the camera | not drawn (clipped at the near plane, never mirrored) | `hide`: hidden. `pin`: edge chip, its direction taken from the camera-space vector, not from a projected point. |
| Hidden behind terrain | **drawn anyway in v1** (x-ray) | drawn |
| Too far | screen-style strokes keep their pixel width; spheres keep `minRadiusPx` (4 px) | hides past `maxDistanceM` (default 800 m) |

Because v1 always draws through terrain, the brief tells agents to frame shots so marks are not misleading:
a box behind a hill still shows. `Draw3D.Inspect` reports nothing about terrain occlusion in v1.

## Motion

- Default ball speed: the path length divided by `durationSec` (default 4 s), with ease-in-out at the ends
  for `once` and `pingpong`, and linear for `loop`.
- Reduced motion: the settings toggle `Reduce motion` and a per-scene `motion:"reduced"` turn off dash
  scrolling and ring pulses, make a `follow` sphere step in quarter-traversal jumps instead of gliding, and
  make a `reveal` appear in one step when it completes. Explicit `SetPlayback` seeks still work. (Exact
  rules: spec `04-scene-model.md` § Motion rules.)
- Fades: scene creation fades in over 200 ms, and `CloseScene` fades out over 200 ms, unless `fade: 0`.
  The name is free again at once. Expiry, map changes and owner loss remove marks immediately. A take that
  needs hard cuts sets `fade: 0`.

## Hierarchy

At most one object per scene should use `focus`. Other objects use the default alpha. The `emphasis`
field (`"primary"` | `"secondary"`) scales alpha (1.0 vs 0.6). Secondary objects lose decorative motion
(dash scrolling, ring pulses) but keep the motion that carries meaning (`follow`, `reveal`).
