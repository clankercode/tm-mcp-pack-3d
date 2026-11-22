# Path points by reference (`pointsRef`): design

Status: **proposed, not implemented** (2026-11-23). This follows perf step 1 (animated paths no longer re-encode
every stroke). Once accepted, the normative text goes into `docs/spec/04-scene-model.md` and `05-tools.md`, and
this file is retired.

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
 "pointsRef": {"file": "tm-mcp-pack-presentations/car-paths/ch7e.json", "at": "/draw/0/points"}}
```

| Field | Type | Default | Meaning |
|---|---|---|---|
| `pointsRef.file` | string | required | Path relative to Openplanet's `PluginStorage/` folder. Segments match `[A-Za-z0-9_.-]+` and are separated by `/`. No `..`, no empty segment, no absolute path. Must end in `.json`. |
| `pointsRef.at` | JSON pointer (RFC 6901) | `""` | Where the points array sits in the file. `""` means the file's root is the array. `/draw/0/points` reads a `car_path.py` output file as written. |

- **Root:** the PluginStorage folder, i.e. the parent of `IO::FromStorageFolder("")`. Any plugin's storage can
  be read, so Present writes recordings into its own folder and Draw3D reads them. Nothing outside
  PluginStorage is reachable.
- **When it is read:** in transaction step 1 (validate into a detached candidate), synchronously, and the
  points are copied into the object. This is a snapshot: later edits to the file do not change the scene. To
  reload, re-send the object (`ApplyScene` replace). A rejected request reads the file but changes nothing.
- **Limits:**
  - The file may be at most 4 MiB, checked by size before it is read (`limit_file`, a new code).
  - The array behind `at` follows the inline rules: 2–2048 `[x,y,z]` items, finite coordinates
    ≤ 100000 m. The same codes apply (`limit_points`, `bad_value`), with paths like
    `objects[2].pointsRef.at[17]`.
  - The request size limit (1 MiB) does not count the file.
- **Errors:**
  - `bad_value` (path `…pointsRef.file`): a file name that breaks the rules above.
  - `bad_reference` (path `…pointsRef.file`): a missing or unreadable file, with a hint naming the resolved
    folder. The message never quotes file content.
  - `bad_value` (path `…pointsRef.at`): a file that is not JSON, or a pointer that misses or does not
    name an array.
  - `bad_request`: both `points` and `pointsRef`, or neither.
- **Inspect / Status:** the object reports `pointsRef` as sent, plus `pointsLoaded: {count, bytes, fnv1a}`.
  Present can log that small digest as proof of which recording was drawn, instead of the points.
- **`SamplePath`:** the inline form accepts `pointsRef` in place of `points`, with the same rules.
- **Exports (`06-exports.md`):** `PathBuilder.PointsRef(const string &in file, const string &in at = "")`. Plugin
  callers can already pass points in memory without JSON; this keeps the two surfaces at parity.
- **Schema:** `path` becomes `oneOf: [{required: [points]}, {required: [pointsRef]}]`; `pointsRef` is
  `{file: string, at?: string}` with `additionalProperties: false`.

## What it costs

- **Event size:** a 6-path shot's `do` input goes from ~150 KB to ~600 bytes. Each event carries a reference
  of about 100 bytes per path.
- **Draw cost:** none per frame. The points end up in the same `PathObj` as inline points, so perf step 1's
  slice cache applies unchanged.
- **One file read per commit:** a 4 MiB JSON parse in a tool call is a one-off cost of tens of ms. Present
  sends paths in setup cues, not per frame.

## Gates to prove at implementation

1. **Cross-folder read:** `IO::File` can read another plugin's PluginStorage file under Openplanet's
   sandboxing. If it cannot, fall back to a Draw3D-owned drop folder (`PluginStorage/tm-mcp-pack-3d/paths/`)
   that Present writes into, and change the root rule to match.
2. **Lease instances:** each lease has its own prefix (and PluginStorage), and Present's host tool writes car
   paths on the host. Copying the file into the lease's `OpenplanetNext/PluginStorage/...` is the consumer's
   job; `bad_reference`'s hint names the folder that was searched.

## Out of scope

- Raising the 2048 input-point cap. That is a separate decision, with its own budget check against the
  flattening ceiling (16384 points after smoothing).
- Live-reloading when the file changes.
- Point formats other than JSON arrays of `[x,y,z]` (binary, CSV, ghosts or replays).
