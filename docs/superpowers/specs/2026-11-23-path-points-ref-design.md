# Path points by reference (`pointsRef`): design

Status: **implemented** (2026-11-23), in `src/PointsRef.as`. Both gates below were proven live on lease l6. The
normative text still has to move into `docs/spec/04-scene-model.md` and `05-tools.md`; this file is retired once
it has.

## Problem

Recorded car paths are 300–1000 points, and a multi-path shot draws 6 of them. Inline, one 1000-point path is
about 21–25 KB of compact JSON. Present (tm-mcp-pack-presentations) limits both the cue sheet and the input of
each `do` call:
- **Event cap:** Present copies every `do` input into a `cue.dispatch` event, and any event over 16 KiB taints
  the take (docs/demo/route-v2.1.md § Present limits). One inline 1000-point path breaks a take on its own.
- **Sheet cap:** the cue sheet's source is limited to 256 KiB. Six such paths are ~150 KB of a sheet that is
  already 161 KB.

**Goal:** a path can name its points instead of carrying them, so the request (and Present's event) stays small.

## Design

A `path` object takes exactly one of `points` or `pointsRef`:

```json
{"id": "car0", "kind": "path", "smooth": "catmull",
 "pointsRef": {"file": "tm-mcp-pack-presentations/car-paths/v21-prefix.json", "at": "/draw/0/points"}}
```

| Field | Type | Default | Meaning |
|---|---|---|---|
| `pointsRef.file` | string | required | Path relative to Openplanet's `PluginStorage/` folder. Segments match `[A-Za-z0-9_.-]+` and are separated by `/`. No `.` or `..` segment, no segment ending in `.`, no empty segment, no Windows device name (`con`, `nul`, `com1`… before the first `.`, any case; live, `nul.json` reached the NUL device), no absolute path, no backslash, at most 256 characters. Must end in `.json`. |
| `pointsRef.at` | JSON pointer (RFC 6901) | `""` | Where the points array sits in the file. `""` means the file's root is the array. `/draw/0/points` reads a `car_path.py` output file as written. `~1` is `/` and `~0` is `~`. |

- **Root:** the PluginStorage folder, i.e. the parent of `IO::FromStorageFolder("")`. Any plugin's storage can
  be read, so Present writes recordings into its own folder and Draw3D reads them. Nothing outside
  PluginStorage is reachable.
- **Where the file goes (for the consumer's copy step):** the game instance's own
  `OpenplanetNext/PluginStorage/<file>`.
  - On a lease, from the host: `~/tm-instances/running/tmN-<slug>/openplanet/PluginStorage/<file>`, which is
    `~/.local/share/tm2020-multibox/compatdata-N/pfx/drive_c/users/steamuser/OpenplanetNext/PluginStorage/<file>`.
  - Inside the game, that same folder is `C:/users/steamuser/OpenplanetNext/PluginStorage/`; that is the
    folder `bad_reference`'s hint names.
  - Lease overlays are wiped when the lease stops, so copy the file in every time a lease starts.
- **When it is read:** in transaction step 1 (validate into a detached candidate), synchronously, and the
  points are copied into the object. It is a snapshot: later edits to the file do not change the scene.
  - **To reload:** re-send the object (`ApplyScene` put). An `ApplyScene` patch of any field also re-reads,
    because a patch re-normalizes the whole object.
  - **On rejection:** a rejected request reads the file but changes nothing.
- **Canonical form (`GetScene`):** keeps `pointsRef` (`at` filled in, listed in `defaultedById` when omitted)
  and never inlines the points, so a GetScene object can be sent back as it is.
- **Limits:**
  - The file may be at most 4 MiB (`limit_file`, a new code), checked by size before it is read and by length
    after it (the file can grow in between).
  - The array behind `at` follows the inline rules: 2–2048 `[x,y,z]` items, finite coordinates
    ≤ 100000 m. The same codes apply (`limit_points`, `bad_value`), with paths like
    `objects[2].pointsRef.at[17]`.
  - The request size limit (1 MiB) does not count the file.
- **Errors:**
  - `bad_value` (path `…pointsRef.file`): a file name that breaks the rules above, or a file that is not a
    JSON object or array.
  - `bad_reference` (path `…pointsRef.file`): a missing or unreadable file, with a hint naming the searched
    folder. The message never quotes file content.
  - `bad_value` (path `…pointsRef.at`): a pointer that misses or that names something other than an array.
  - `bad_request` (path `…pointsRef`): both `points` and `pointsRef`. Neither gives `bad_value` at `…points`,
    as before.
- **Inspect:** a path drawn from a file reports `pointsRef` {file, at} plus `pointsLoaded: {count, bytes, fnv1a}`.
  `fnv1a` is FNV-1a 32 over `Json::Write` of the points array read. Present can log that small digest as
  proof of which recording was drawn, instead of the points.
- **`SamplePath`:** the inline form accepts `pointsRef` in place of `points`, with the same rules.
- **Exports (`06-exports.md`):** `Draw3D::PathRef(id, file, at = "", widthPx = 4, color = "accent")` in
  `Exports/Draw3DBuild.as`, next to `PathPoints`.
- **Schema:** `path` becomes `oneOf: [{required: [points]}, {required: [pointsRef]}]`; `pointsRef` is
  `{file: string (pattern), at?: string}` with `additionalProperties: false`. The bridge's own validator
  checks only top-level keys; the normalizer is the authority.

## What it costs

- **Event size:** a 6-path shot's `do` input goes from ~150 KB to ~600 bytes. Each event carries a reference
  of about 100 bytes per path.
- **Draw cost:** none per frame. The points end up in the same `PathObj` as inline points, so perf step 1's
  slice cache applies unchanged.
- **One file read per commit:** a 4 MiB JSON parse in a tool call is a one-off cost of tens of ms. Present
  sends paths in setup cues, not per frame.

## Gates (both proven live, lease l6, 2026-11-23)

1. **Cross-folder read: passes.** Draw3D read `PluginStorage/tm-mcp-pack-presentations/car-paths/*.json`,
   another plugin's folder, through CreateScene, SamplePath and Inspect. The drop-folder fallback is not
   needed. The suite's `PointsRef_StorageRoundTrip` also checks Draw3D's own folder end to end.
2. **Lease instances: as designed.** Each prefix has its own PluginStorage; the copy step is the consumer's
   (see *Where the file goes*).

Evidence: `docs/evidence/points-ref/` (notes, the drawn 2.1 km drive).

## Out of scope

- Raising the 2048 input-point cap. That is a separate decision, with its own budget check against the
  flattening ceiling (16384 points after smoothing).
- Live-reloading when the file changes.
- Point formats other than JSON arrays of `[x,y,z]` (binary, CSV, ghosts or replays).
- Symlinks inside PluginStorage: they are followed. Anyone who can plant one already has filesystem access.
