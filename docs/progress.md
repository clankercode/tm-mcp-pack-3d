# Draw3D progress

Append new checkpoints below; retain earlier evidence.

## 2026-11-19 — Task 1: Scaffold and staging (live verification blocked)

- Manifest version `0.1.0`. Staged source matched `src/` with `diff -qr --exclude=bin --exclude=info.toml` (exit 0, no output); the generated manifest also matched with `cmp`. DEV staged tree digest (sorted relative-path `sha256sum` listing, then SHA-256): `50fed942f3144f072c7fb1231c2c7fc670983822da73afe1cfa706af42d08881`.
- `openplanet-lsp` 0.8.0 checked against the live folder's type DB: `type db: op=1.29.14 (next, Public, 6fd4200f)  game op=1.29.14  mp=2026-02-03 03:51:19`. DEV: `0 errors/warnings (8 info hidden: 5 unused field, 2 unused enum value, 1 unused function — --show-info to list)`. Release: `0 errors/warnings (9 info hidden: 5 unused field, 2 unused function, 2 unused enum value — --show-info to list)`.
- `./build.sh release-check` and `unzip -t tm-mcp-pack-3d.op` passed with no native artifact (R3). Host-only fixtures passed for empty and transitive dependent ordering, retry preservation, enabled-state restoration, stale/later-error log rejection, and archiving only the current DLL without overwriting an existing image. No real DLL was loaded and the native build lane was not exercised.
- RED: `Json_Test.as` existed before `Draw3D::Err`; the DEV source checker did not diagnose the absent function (0 errors/warnings, one unused-function info). No runtime RED was possible. GREEN: the test runner reached `registry: 1 [Test] functions, all registered`; both DEV commands staged and passed LSP, then stopped at `ControlPlugin status` with `Could not reach TM Control MCP at 127.0.0.1:30006: [Errno 111] Connection refused` (bridge CLI exit 4). The authorized game PID `2382886` was absent and there was no listener on `30006`. No other game instance was used.
- The specified `Openplanet.log` had 893318 bytes before and after the attempts; no new load/error/self-check lines. Last line (historical, not from the build):

  ```text
  [   ScriptRuntime] [  LOG] [16:43:50.188] [spike-prevent-logged-out-clearing]  [PLOC] heartbeat #55320: status=Connected error=WebServices/A-AA-01-09 | A=on B=on C=on D=off enabled=yes mode=freeze connErrPage=hidden
  ```

  No game compile ran, so there is no game/LSP discrepancy to add to the LSP todo file. Once the bridge for this data folder is available again, rerun `./build.sh dev` and `tools/run-plugin-tests.sh` and append the fresh runtime evidence.

## 2026-11-19 — Task 1: fix round 1 + live verification (lease instance 5)

Review fixes (`6c52dd0`):

1. The bridge's private prefix helper required a second argument, so a responding bridge would hit `TypeError` before load. The reloader now resolves the Wine prefix and process identity from the socket owner in `/proc`, checks the staged destination against the bridge's user Plugins folder, and passes `TM_MCP_PORT` to `call.py --port` (default `30006`). `OPENPLANET_DIR` selects the staged data folder and log.
2. Including the log inode in the recovery key stranded the dependent snapshot on rotation. The snapshot is now keyed by destination, Wine prefix, and listener identity (boot ID, PID, and process start time). The log inode and offset apply only to the fresh evidence for each attempt. The fixture proves the failed attempt retains the snapshot, a different process does not reuse it, and a valid retry restores the dependent and its enabled state.
3. Staging never pruned superseded DLLs. With a native artifact present, staging now checks `/proc/<pid>/maps`, keeps the current DLL and any mapped one, and retains old DLLs if the scan cannot establish their mapping status. It removes only superseded images confirmed unmapped. The no-artifact R3 path is unchanged; this behavior was exercised with fake process maps, not real DLLs.

Host fixture command (from the repository root):

```sh
python3 -B -m unittest discover -s /home/xertrov/src/openplanet/my-plugins/tm-mcp-pack-3d/tools -p test_build_tools.py -v
```

```text
test_empty_dependents_checks_destination_and_loads_via_lease_port (test_build_tools.BuildToolsTests.test_empty_dependents_checks_destination_and_loads_via_lease_port) ... ok
test_prune_keeps_current_mapped_and_unknown_images (test_build_tools.BuildToolsTests.test_prune_keeps_current_mapped_and_unknown_images) ... ok
test_rotated_log_retry_restores_saved_dependents (test_build_tools.BuildToolsTests.test_rotated_log_retry_restores_saved_dependents) ... ok

----------------------------------------------------------------------
Ran 3 tests in 0.728s

OK
```

Live commands: `./build.sh dev` and `tools/run-plugin-tests.sh` with `OPENPLANET_DIR=/home/xertrov/.local/share/tm2020-multibox/compatdata-5/pfx/drive_c/users/steamuser/OpenplanetNext` and `TM_MCP_PORT=30500`. PID `3734302`, Openplanet `1.29.14` and engine `2026-02-03 03:51:19`. The bridge found no loaded dependents. Source diff and generated manifest comparison passed on the exact staged bytes. Final staged digest: `50fed942f3144f072c7fb1231c2c7fc670983822da73afe1cfa706af42d08881`.

```text
0 errors/warnings (8 info hidden: 5 unused field, 2 unused enum value, 1 unused function — --show-info to list) in /home/xertrov/.local/share/tm2020-multibox/compatdata-5/pfx/drive_c/users/steamuser/OpenplanetNext/Plugins/tm-mcp-pack-3d
```

`Openplanet.log` exact numbered excerpts: baseline GREEN, runtime RED (temporarily made `Err` return `wrong.path`; runner exited 1), then two GREEN runs after restoring the source. The final fresh window `[490079, 497653)` had two loads, two passing suites, and no attributable compile error.

```text
3579:[    ScriptEngine] [ TRAC] [17:39:57.786] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
3583:[   ScriptRuntime] [  LOG] [17:39:57.787] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 1 passed, 0 failed
3615:[    ScriptEngine] [ TRAC] [17:40:27.921] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
3618:[   ScriptRuntime] [ WARN] [17:40:27.922] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Err_HasCodeAndPath: Expected path a.b
3619:[   ScriptRuntime] [  LOG] [17:40:27.922] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 0 passed, 1 failed
3655:[    ScriptEngine] [ TRAC] [17:41:08.618] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
3659:[   ScriptRuntime] [  LOG] [17:41:08.619] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 1 passed, 0 failed
3685:[    ScriptEngine] [ TRAC] [17:41:13.282] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
3689:[   ScriptRuntime] [  LOG] [17:41:13.282] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 1 passed, 0 failed
```

## 2026-11-19 — Task 1: Fix round 2

- DLL pruning matches mapped device and inode, not basename. If a file-backed entry lacks a usable identity, pruning resolves it through the mapper’s `/proc/<pid>/root`; if that fails, it retains all superseded images. The two-prefix fixture proves that mapping the same basename in a different prefix does not protect an unmapped copy.
- The process scan recognizes `Trackmania` and `Trackmania.exe`. The no-extension fixture proves that the former protects a mapped DLL.
- Listener lookup matches the IPv4 bridge endpoint (or compatible wildcard/dual-stack bindings), ignoring unrelated IPv4 addresses and `::1` at the same port. The listener fixture includes both unrelated bindings.
- The three new fixtures failed before the fixes (two assertion failures and one ambiguous-listener error). All six host fixtures passed afterward. No AngelScript changed and no live reload was run for this round.

```text
$ python3 tools/test_build_tools.py
......
----------------------------------------------------------------------
Ran 6 tests in 1.431s

OK
```

## 2026-11-19 — Task 2: validation core

- Files changed: `src/Validate.as`, `src/Colors.as`, `src/Validate_Test.as`, `src/Colors_Test.as`,
  `src/TestKit.as` (registrations only), and `docs/progress.md`.
- Ran `tools/run-plugin-tests.sh` on leased instance 5 (`TM_MCP_PORT=30500`), using its Proton
  `OpenplanetNext` directory. Openplanet `1.29.14` (`6fd4200f`), game build `2026-02-03 03:51:19`,
  Draw3D `0.1.0` (unchanged). The managed reload found no loaded dependents. The DEV self-check log is
  the observable surface for this deterministic, non-rendering task; no separate UI demo was needed.
- The source and generated manifest matched the exact staged files checked and loaded. Final DEV staged
  tree digest (sorted relative-path `sha256sum` listing, then SHA-256):
  `33b7fe142678500b402a830527f9a14a973e5aef1253d55890a4fb1367c60b96`.

RED: With only the tests, the staged LSP check stopped the runner before reload (31 errors for missing
interfaces). Temporary interface stubs let the tests run in Openplanet; the stubs were replaced before
commit. The decimal regression then reproduced a float-boundary mismatch before its fix. Numbered
`Openplanet.log` excerpts (initial live RED window `[522916, 530276)`):

```text
3911:[   ScriptRuntime] [ WARN] [17:52:17.689] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / ParseColor_Named: Expected accent to be opaque #FFB020
3917:[   ScriptRuntime] [ WARN] [17:52:17.690] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Num_OutOfRangeRecordsPath: Expected bad_value at obj.r
3921:[   ScriptRuntime] [ WARN] [17:52:17.690] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Id_RejectsLeadingDot: Expected bad_value at obj.id
3923:[   ScriptRuntime] [ WARN] [17:52:17.690] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / NoUnknownKeys_NamesTheKey: Expected bad_request at obj.zzz
3924:[   ScriptRuntime] [ WARN] [17:52:17.690] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Vec3_RejectsNonFinite: Expected bad_value at obj.at[0]
3926:[   ScriptRuntime] [ WARN] [17:52:17.690] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Vec3_RejectsOverCoordinateLimit: Expected bad_value at obj.at[0]
3931:[   ScriptRuntime] [  LOG] [17:52:17.690] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 2 passed, 19 failed
4227:[   ScriptRuntime] [ WARN] [17:58:07.448] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Num_DistinguishesMissingFromWrongType: Expected inclusive decimal minimum
```

GREEN: Two final reloads in fresh log windows `[571331, 578263)` and `[578263, 584980)`; no Draw3D
compiler errors, warnings, or deprecations and no missed game compile diagnostic to file.

```text
4278:[    ScriptEngine] [ TRAC] [17:58:43.651] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
4302:[   ScriptRuntime] [  LOG] [17:58:43.653] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 21 passed, 0 failed
4331:[    ScriptEngine] [ TRAC] [17:58:48.291] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
4355:[   ScriptRuntime] [  LOG] [17:58:48.293] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 21 passed, 0 failed
```

Staged DEV LSP summary (the non-DEV source check also reported zero errors/warnings):

```text
0 errors/warnings (8 info hidden: 5 unused field, 2 unused enum value, 1 unused function — --show-info to list) in /home/xertrov/.local/share/tm2020-multibox/compatdata-5/pfx/drive_c/users/steamuser/OpenplanetNext/Plugins/tm-mcp-pack-3d
```

## 2026-11-19 — Task 2 fix round 1

- Made tolerance assertions reject non-finite values; added a same-length hex string with an invalid
  prefix and pinned `Num`'s inclusive float-precision bounds.
- `tools/run-plugin-tests.sh` on leased instance 5 (`TM_MCP_PORT=30500`): source and manifest matched
  the staged files; Openplanet LSP reported 0 errors/warnings. Fresh `Openplanet.log` window:
  `[600032, 607084)`.

```text
4523:[   ScriptRuntime] [  LOG] [18:05:29.840] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 22 passed, 0 failed
```

## 2026-11-19 — Task 1: Fix round 3

- Pruning now retains a superseded DLL if any `Trackmania` or `Trackmania.exe` maps entry matches by device/inode **or** basename. The basename check protects files whose identities differ under fuse-overlayfs; retaining same-named copies in other prefixes is an accepted tradeoff. Missing or unreadable maps, unresolved identities, and failed candidate stat calls retain the images. The fixtures also verify that an unmapped image is pruned and that a matching identity works under a different basename.
- Managed reload now checks both IPv4 and IPv6 tables before selecting a listener owner. A wildcard IPv4 listener and an IPv4-mapped IPv6 listener on the same port with different owners cause an ambiguity error. Unrelated addresses are still ignored.
- Before the changes, the fixtures reproduced two unsafe deletions, an uncaught stat error, and a missed listener ambiguity. No AngelScript changed and no live reload was run for this round.

```text
$ python3 tools/test_build_tools.py
........
----------------------------------------------------------------------
Ran 8 tests in 1.700s

OK
```

## 2026-11-19 — Task 3: path sampler

- Files changed: `src/Paths.as`, `src/Paths_Test.as`, `src/TestKit.as` (registrations only), and
  `docs/progress.md`.
- Ran `tools/run-plugin-tests.sh` only on leased instance 5 (`TM_MCP_PORT=30500`) using its Proton
  `OpenplanetNext` directory. Openplanet `1.29.14` (`6fd4200f`), game build `2026-02-03 03:51:19`,
  Draw3D `0.1.0` (unchanged). No loaded dependents. The DEV self-check log is the observable surface
  for this deterministic sampler; `SamplePath` and renderer agreement is an integration check for
  when both consumers exist.
- Canonical source and generated manifest matched the exact staged files checked and loaded. Final
  staged DEV tree digest (sorted relative-path `sha256sum` listing, then SHA-256):
  `9d8ef9645a7a5ed53162d4213bfc0585138774ea361c0a9acf25d91f72bef765`.

RED: The tests-only staged check reported 13 errors for missing sampler interfaces and did not
reload. Temporary interface stubs compiled and produced the live assertion failures below
(`Openplanet.log` bytes `[611899, 621224)`). The last two lines are from a separate precision
regression: casting the lerp fraction to float rounded a sample 1 mm from the end onto the endpoint
(`[642301, 651432)`).

```text
4615:[   ScriptRuntime] [ WARN] [18:07:43.222] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Sample_Reversal: Expected a valid path, got
4616:[   ScriptRuntime] [ WARN] [18:07:43.222] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Sample_OpenEnds: Expected a valid path, got
4617:[   ScriptRuntime] [ WARN] [18:07:43.222] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Sample_JoinUsesUnitDirections: Expected a valid path, got
4618:[   ScriptRuntime] [ WARN] [18:07:43.222] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Sample_PreservesSmallDistanceAtLargeS: Expected a valid path, got
4619:[   ScriptRuntime] [ WARN] [18:07:43.222] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Sample_ZeroLengthAndNull: Unexpected position at 42: <0, 0, 0>
4620:[   ScriptRuntime] [ WARN] [18:07:43.222] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Closed_RepeatEqualsNoRepeat: Expected a valid path, got
4621:[   ScriptRuntime] [ WARN] [18:07:43.222] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Dedup_1mm: Expected a valid path, got
4622:[   ScriptRuntime] [ WARN] [18:07:43.222] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Catmull_PassesThroughPoints: Expected a valid path, got
4623:[   ScriptRuntime] [ WARN] [18:07:43.222] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Catmull_ChordError2cm: Expected a valid path, got
4624:[   ScriptRuntime] [ WARN] [18:07:43.222] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Catmull_SpanSubdivisionCap: Expected a valid path, got
4625:[   ScriptRuntime] [ WARN] [18:07:43.222] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Degenerate_AllSamePoint: Expected degenerate_geometry, got
4626:[   ScriptRuntime] [ WARN] [18:07:43.223] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Limit_16384: Expected a valid path, got
4627:[   ScriptRuntime] [ WARN] [18:07:43.223] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Clamp_And_Wrap: Expected a valid path, got
4628:[   ScriptRuntime] [ WARN] [18:07:43.223] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / SpacedS_GridAndSeam: Expected a valid path, got
4629:[   ScriptRuntime] [ WARN] [18:07:43.223] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / SpacedS_4096: Expected a valid path, got
4630:[   ScriptRuntime] [  LOG] [18:07:43.223] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 22 passed, 15 failed
4853:[   ScriptRuntime] [ WARN] [18:13:01.635] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Sample_PreservesSmallDistanceAtLargeS: Unexpected position at 100000: <0, 0, 0>
4865:[   ScriptRuntime] [  LOG] [18:13:02.051] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 36 passed, 1 failed
```

GREEN: Two fresh reloads (`[652450, 661637)` and `[661637, 670726)`) passed all 37 tests, including
15 sampler tests. No Draw3D compiler errors, warnings, or deprecations; no LSP/game discrepancy.

```text
4906:[    ScriptEngine] [ TRAC] [18:13:42.773] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
4946:[   ScriptRuntime] [  LOG] [18:13:43.188] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 37 passed, 0 failed
4978:[    ScriptEngine] [ TRAC] [18:13:48.332] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
5018:[   ScriptRuntime] [  LOG] [18:13:48.732] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 37 passed, 0 failed
```

Staged DEV LSP summary (non-DEV source check also reported zero errors/warnings):

```text
0 errors/warnings (8 info hidden: 5 unused field, 2 unused enum value, 1 unused function — --show-info to list) in /home/xertrov/.local/share/tm2020-multibox/compatdata-5/pfx/drive_c/users/steamuser/OpenplanetNext/Plugins/tm-mcp-pack-3d
```

## 2026-11-19 — Task 1: Fix round 4

- Finding (high): `tools/prune-dlls.py` stored each candidate's device/inode before the `/proc` scan and checked only that stored value before deleting. If the path was replaced during the scan with a hard link to a DLL mapped under a different basename, neither the stale identity nor the basename matched, and `unlink()` deleted the replacement.
- Change: just before each `unlink`, the script runs `lstat` on the candidate again. The file is deleted only if the new identity equals the identity from before the scan, the new identity is not mapped, and the basename is not mapped. A changed identity or a failed re-stat retains the file. A header comment lists the accepted, deferred limitations: a game started after PID enumeration, and processes hidden by `hidepid`.
- New fixture `test_prune_retains_candidate_swapped_during_scan`: the candidate is atomically replaced after the scan, first with a hard link to a DLL mapped as `alias.dll` and then with an unmapped new file. Both cases must retain it. Before the fix, the fixture failed (`old.exists()` was False). No AngelScript changed and no live reload was run.

```text
$ python3 tools/test_build_tools.py
.........
----------------------------------------------------------------------
Ran 9 tests in 3.323s

OK
```

## 2026-11-19 — Task 3 fix round 1

- Finding 1 (important): `SpacedS` treated a closed seam as a repeat only when `s == g.length` exactly. Float32 corners give lengths like 160.0000029 m, so the 5 m grid gave 33 samples, the last one 2.9 µm from s=0. It now uses the sampler's 1 mm "same point" rule (`kMinPathSpan`). A closed path stops when `g.length - s < kMinPathSpan`. On an open path, an `s` within 1 mm of the end is the endpoint: it is recorded as exactly `g.length`, and the grid stops there.
- Finding 2: `SpacedS(PathGeom@ g, double spacingM, uint maxSamples, string &out errCode)`. `errCode` is `""`, `bad_value` (spacing ≤ 0 or not finite) or `limit_samples` (more than `maxSamples`). Only `src/Paths_Test.as` calls it; no Task 4 file does.
- Finding 3: `Catmull_SpanSubdivisionCap` now requires each span to reach exactly 64 pieces (1 + 64 + 64 points). `Catmull_ChordError2cm` also checks that every flattened interior point is within 0.02 m of the 4096-sample reference polyline. New tests: `Limit_16384_ExactBoundary` (a closed loop of 256 × 20 km spans flattens to exactly 16384 points and is accepted; the open path with 256 spans gives 16385 and `limit_points`) and `Sample_TinyNegativeClosed` (`s = -1e-300` gives `pts[0]`).
- Finding 4: `BuildPath` returns `limit_points` for more than 2048 input points (`kMaxPathInputPoints`, spec 04 § Limits), counted before dedup. The 2048 limit makes the old post-dedup 16384 input check unreachable, so it was removed. New test `BuildPath_InputLimit2048`: 2048 points are accepted; 2049 distinct points, or 2049 identical points, give `limit_points`.
- New test `SpacedS_FloatNoisySeam` uses the exact square from the finding. Closed: 32 samples, the last at 155. Open (the square plus its first corner again): 33 samples, the last exactly `length`. A float-short 39.999999 m edge: 9 samples, the last exactly `length`.

RED: the new tests and signature, with the old exact-equality seam guard still in place (instance 5, `Openplanet.log` bytes `[790081, 798754)`):

```text
5979:[   ScriptRuntime] [ WARN] [19:05:26.328] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / SpacedS_FloatNoisySeam: Expected 32 samples and none at the closed seam, got 33
5981:[   ScriptRuntime] [  LOG] [19:05:26.337] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 40 passed, 1 failed
```

GREEN: after the seam fix (`[801643, 810671)`). No Draw3D compiler errors or warnings in the build section; no LSP/game discrepancy.

```text
6028:[    ScriptEngine] [ TRAC] [19:06:27.532] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
6072:[   ScriptRuntime] [  LOG] [19:06:29.143] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 41 passed, 0 failed
```

Staged DEV LSP summary:

```text
0 errors/warnings (8 info hidden: 5 unused field, 2 unused enum value, 1 unused function — --show-info to list) in /home/xertrov/.local/share/tm2020-multibox/compatdata-5/pfx/drive_c/users/steamuser/OpenplanetNext/Plugins/tm-mcp-pack-3d
```

## 2026-11-19 — Task 4: object model and scene store

- Files changed:
  - new `src/Objects.as`: typed `Obj`/`BoxObj`/`PathObj`/`SphereObj`/`RingObj`/`CalloutObj`, `NormalizeObject`, `CanonicalJson`, anchors, dashes, colour-paired defaults;
  - new `src/ObjectKinds.as`: per-kind normalisers, split out to keep Objects.as under about 600 lines;
  - new `src/Scenes.as`: `Scene`, `SceneStore`, transactions, references, TTL, epochs, `g_store`;
  - new `src/Limits.as`, `src/Wrap.as` (R2 `WrapText`), `src/Clock.as` (R1) and `src/RendererState.as` (stub);
  - new tests `src/Objects_Test.as`, `src/Scenes_Test.as`, `src/Limits_Test.as`, `src/Wrap_Test.as`;
  - `src/TestKit.as` (registrations only);
  - `src/Validate.as`: `V.Fail` is now public, so normalisers can record `degenerate_geometry`, `limit_points` and `unsupported_visibility`;
  - this file.
- Ran `tools/run-plugin-tests.sh` only on leased instance 5 (`TM_MCP_PORT=30500`), using its Proton `OpenplanetNext`. Openplanet `1.29.14` (`6fd4200f`), game build `2026-02-03 03:51:19`, Draw3D `0.1.0` (unchanged). No loaded dependents. Paths.as is at Task 3 fix `626321c`; this task relies on its 2048-point `BuildPath` limit and does not call `SpacedS`.
- Tests: the 25 named in the brief, plus 9 more:
  - `Canonical_RoundTripsThroughPut`: 8 objects of every kind; `canonical → put → canonical` is identical, with nothing defaulted;
  - `Clock_AdvanceAndSeek`: R1 advance and seek, plus `SetPlayback` play/pause/seek/rate/manual and the horizon-0 `t` rejection;
  - `Patch_DottedPathsKindAndNull`;
  - `Create_WarnsOnLikelyMistakes`: boxes over 5 km, path points more than 5 km apart;
  - `Limits_TotalBudgets`: 4096 objects and 256 scenes in total;
  - `WrapText_GreedyAtSpaces` and `WrapText_FourLineLimit` (R2).
- Design notes, for review:
  - **Transactions.** Each write normalises the whole request into a detached `Scene.Copy()` candidate. Ops apply in order. References and budgets are checked once, against the final candidate, and the result is published with a single assignment.
    - A `remove` whose dependants are removed or retargeted later in the same request therefore succeeds (Review Focus 1).
    - A dangling dependant is reported at the removing op's path (`ops[0].id`, or `ops[0].kind` for `removeWhere`). A wrong-kind target replaced by `put` is reported at `ops[i].object.kind`.
  - **References.** Chains are followed through `follow.path` and `anchor.object`. A loop, or more than 4 links, gives `bad_reference`. `at: top` needs a box target; `start`/`end`/`{t}` need a path.
  - **Patches.** `patch` sets dotted paths into a copy of the stored sparse input, then normalises it in full. A `null` value removes the field, so its default (including a colour-paired one) applies again. `kind` and `id` cannot be patched.
  - **Canonical JSON.** It is the sparse input with every default filled in. `defaultedById` lists those fields. An object that is put back canonically keeps every field explicit, so a later colour change no longer moves its derived defaults (`Put_CanonicalKeepsDash`).
  - **Revision conflict.** `revision_conflict` puts `currentRevision` at the top level of the error envelope, next to `code`.
  - **CreateScene replace.** A `replace:true` create continues the old revision sequence rather than restarting at 1, so a stale `expectRevision` can never match the new scene. It also takes a new `createdSeq`.
  - **TTL.** A TTL starts at the first `Tick` (or `SetNow`) if the store has not yet seen real time.
  - **Store time.** The store never reads `Time::Now`: TTLs use `Tick(nowMs, …)` and playback uses `deltaSec`.
- Finding (runtime; the LSP cannot see it): Openplanet parses some decimal literals one ulp high, even in a `double` context.
  - Logged by a temporary probe test (removed again) at line 8267: `0.001` → `0.0010000000000000002`, `double(250) * 0.001` → `0.25000000000000006`, `0.16` → `0.16000000000000003`. Dyadic literals and `1.0 / 1000.0` are exact (line 8400).
  - The spec's `deltaSec = double(dt) × 0.001` therefore cannot give "exactly 0.5 s" for 250 ms at rate 2 (line 8125, `got 0.5` printed at 6 digits). `Clock.as` provides `MsToSec(dt) = double(dt) / 1000.0`, which is exact, for Task 5's `Update(dt)`.
  - `Json::Write` still prints `0.16`, so canonical defaults are unaffected.
- No compile discrepancy between the game and the LSP. The LSP caught both parse errors from this task before staging (the reserved words `out` and `set` used as local names). `/home/xertrov/src/lsp-openplanet/todo-cover-cases-next.txt` does not exist on this machine, and no case was needed.

RED: the tests against signature-only stubs (`Openplanet.log` lines 7388–7421; 33 failures, all new tests). Excerpt:

```text
7388:[   ScriptRuntime] [ WARN] [20:18:01.728] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Box_ExactlyOneForm: Expected a valid object, got null for {'id':'b','kind':'box','min':[0,0,0],'max':[1,2,3]}
7389:[   ScriptRuntime] [ WARN] [20:18:01.728] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Path_ChevronOnTubeRejected: Expected bad_value at o.dash.kind
7397:[   ScriptRuntime] [ WARN] [20:18:01.728] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Terrain_Unsupported: Expected unsupported_visibility at o.visibility
7403:[   ScriptRuntime] [ WARN] [20:18:01.728] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / ApplyScene_RemoveWithRetargetSucceeds: create: expected success, got {"error":"stub","retryable":false,"success":false,"code":"internal"}
7414:[   ScriptRuntime] [ WARN] [20:18:01.728] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Clock_AdvanceAndSeek: Expected a playing clock at 0 with rate 1
7416:[   ScriptRuntime] [ WARN] [20:18:01.730] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Limits_ExactBoundaries: 512 objects: expected success, got {"error":"stub","retryable":false,"success":false,"code":"internal"}
7418:[   ScriptRuntime] [ WARN] [20:18:01.777] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / RequestTooLarge: over 1 MiB: expected request_too_large at '', got internal at '': {"error":"stub","retryable":false,"success":false,"code":"internal"}
7420:[   ScriptRuntime] [ WARN] [20:18:01.778] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / WrapText_FourLineLimit: Expected exactly 4 lines
7421:[   ScriptRuntime] [  LOG] [20:18:01.778] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 41 passed, 33 failed
8125:[   ScriptRuntime] [ WARN] [20:52:21.892] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Clock_AdvanceAndSeek: Expected 250 ms at rate 2 to advance exactly 0.5 s, got 0.5
8132:[   ScriptRuntime] [  LOG] [20:52:22.640] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 73 passed, 1 failed
```

GREEN: two fresh reloads, with no Draw3D warnings or errors in either load section. Final staged DEV tree digest (sorted `sha256sum` listing excluding `bin/`, then SHA-256): `24e9526db8d79d15e4c407e0ff112b91041b2d160ba3b4e294ddd8e65a8d5e9f`.

```text
8620:[    ScriptEngine] [ TRAC] [20:57:29.755] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
8698:[   ScriptRuntime] [  LOG] [20:57:31.973] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 75 passed, 0 failed
8746:[    ScriptEngine] [ TRAC] [20:57:57.258] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
8824:[   ScriptRuntime] [  LOG] [20:57:59.479] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 75 passed, 0 failed
```

Staged DEV LSP summary (the non-DEV source check also reported 0 errors/warnings):

```text
0 errors/warnings (6 info hidden: 4 unused field, 2 unused enum value — --show-info to list) in /home/xertrov/.local/share/tm2020-multibox/compatdata-5/pfx/drive_c/users/steamuser/OpenplanetNext/Plugins/tm-mcp-pack-3d
```

## 2026-11-19 — Task 5: clock and evaluators

- Files changed:
  - `src/Clock.as`: evaluators added after the Task 4 `MsToSec` and `Clock`, which are unchanged. New: `FloorD`, `FollowDuration`, `SceneHorizon`, `EaseInOut`, `EaseInOutInv`, `EvaluatedActive`, `FollowFraction`, `RevealFraction`, `DashPhase`, `PulseScale`.
  - New `src/Clock_Test.as`, holding the 13 tests named in the brief.
  - `src/TestKit.as`: 13 `Reg` lines only.
  - `src/Scenes.as`: `Scene::Horizon()` now delegates to `SceneHorizon(this)`. Its Task 4 body moved to Clock.as unchanged in meaning, so the horizon and `D` are each defined once. SetPlayback already rejected a `t` seek at horizon 0 with `bad_value` at `t`, so no other wiring was needed. `MaxD` is now unused (LSP info only) and was left in place to keep the diff small.
  - This file.
- Ran only on leased instance 5 (`TM_MCP_PORT=30500`), Openplanet `1.29.14` (`6fd4200f`), game build `2026-02-03 03:51:19`, Draw3D `0.1.0` (unchanged). No loaded dependents.
- Design notes, for review:
  - **D.** `FollowDuration(scene, sphere)` gives `durationSec`, or the followed path's `geom.length / speedMps`. It returns 0 if the path cannot be resolved. A non-positive `D` holds the `startT` pose. The evaluators take `D` as a parameter, as the brief's signatures show.
  - **Horizon.** The maximum of `delaySec + D` over follows and of `delaySec + durationSec` over reveals. Dash scrolling and ring pulses never extend it, so a scene that only has dashes and pulses still has horizon 0 (`Seek_T_ZeroHorizonRejected`).
  - **Follow evaluator.** It implements spec 04 steps 1–3 in double precision.
    - The zero-evaluated-active-time rule returns `startT` directly. It covers before and at `delaySec`, and the first reduced step, so `startT: 1` on `loop` holds 1.
    - `Math::Floor` is float-only, so `FloorD` keeps the wrap and reflect exact.
    - Pingpong reverses only when `r > 1`, so `r == 1` (the far end) is still outbound.
  - **Reduced follow.** Active time is floored to multiples of `D/4` and fed through the same evaluator, so easing, wrap and reversal keep their meaning. `once` shows the end pose from its unquantised arrival time `(1 − E⁻¹(startT)) × D`, per the motion table. Example: `startT 0.3`, `D 4` shows 0.8 at 2.79 s and 1 at 2.8 s.
  - **`EaseInOutInv`.** Bisection on [0, 1] in double precision, 20 halvings (interval 2^-20 < 1e-6). Inputs ≤ 0 map to 0 and inputs ≥ 1 to 1.
  - **Reveal.** `RevealFraction` returns the visible share; the renderer applies `from`. Reduced motion gives 0 before `delaySec + durationSec` and 1 from then on. `secondary` still grows.
  - **Dash.** `DashPhase(obj, dash, t, reduced)` is the scroll offset in metres, `t × speedMps` wrapped into `[0, onM + offM)`. Negative speeds wrap to a positive offset. It is 0 (static) for `secondary`, for reduced motion and for `speedMps: 0`.
  - **Pulse.** `PulseScale(ring, t, reduced, alpha)` returns the radius multiplier `scale[0] → scale[1]` over each period, with `alpha` falling from 1 to 0. A ring that is not pulsing, is `secondary`, or is under reduced motion returns 1 with alpha 1 (static, at its base radius).
  - **`Update(dt)`.** Main.as has no frame callback yet. `Advance_MsToSeconds` drives `MsToSec(250)` through `Clock.Advance` and `SceneStore.Tick`, which is the path `Update` will take.

RED: the 13 new tests and the `Scene::Horizon()` delegate, run against signature-only evaluator stubs.
- 11 failed: the 10 evaluator and horizon tests, plus Task 4's `Clock_AdvanceAndSeek`, which reads the horizon.
- `Advance_MsToSeconds` and `Paused_DoesNotAdvance` already passed on Task 4's `Clock`. `Seek_T_ZeroHorizonRejected` passed because the stub horizon is 0.

```text
9240:[   ScriptRuntime] [  LOG] [21:19:23.077] [tm-mcp-pack-3d]  SELFCHECK BEGIN: tm-mcp-pack-3d, 88 registered
9308:[   ScriptRuntime] [ WARN] [21:19:24.609] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Clock_AdvanceAndSeek: Unexpected rate output {"scene":"tour","timeSec":0,"revision":2,"rate":2,"durationSec":0,...}
9311:[   ScriptRuntime] [ WARN] [21:19:24.611] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Seek_T_UsesHorizon: seek t: expected success, got {"path":"t","error":"The scene has no follow or reveal, so its horizon is 0.",...,"code":"bad_value"}
9313:[   ScriptRuntime] [ WARN] [21:19:24.612] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Seek_DoesNotChangeState: seek manual: expected success, got {"path":"t",...,"code":"bad_value"}
9314:[   ScriptRuntime] [ WARN] [21:19:24.612] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Follow_StartTHalf_OnceArrivesAt: before the delay: expected 0.5, got 0
9315:[   ScriptRuntime] [ WARN] [21:19:24.612] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Follow_LoopStartT1_HoldsEndDuringDelay: scene time 0: expected 1, got 0
9316:[   ScriptRuntime] [ WARN] [21:19:24.612] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Follow_Pingpong_ReflectsAndReverses: outbound: expected 0.25, got 0
9317:[   ScriptRuntime] [ WARN] [21:19:24.612] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Follow_InOut_InverseRoundTrip: E(E^-1(0.1)): expected 0.1, got 0
9318:[   ScriptRuntime] [ WARN] [21:19:24.612] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Reduced_QuarterSteps: normal at 2.4: expected 0.6, got 0
9319:[   ScriptRuntime] [ WARN] [21:19:24.612] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Reduced_RevealAllOrNothing: no reveal is fully shown: expected 1, got 0
9320:[   ScriptRuntime] [ WARN] [21:19:24.612] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Secondary_StopsDashNotFollow: primary dash at 1 s: expected 2, got 0
9321:[   ScriptRuntime] [ WARN] [21:19:24.613] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Horizon_IsMaxDelayPlusD: Expected the reveal horizon 6.5, got 0
9329:[   ScriptRuntime] [  LOG] [21:19:25.285] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 77 passed, 11 failed
```

GREEN: two fresh reloads, each 88/88, with no Draw3D warnings or errors in the load sections. Staged DEV tree digest (sorted `sha256sum` listing excluding `bin/`, then SHA-256): `f383a27b784a68d7a9516a4db9f22cbd2245c6c4738136a9cb80c8f472503ffb`.

```text
9429:[    ScriptEngine] [ TRAC] [21:22:40.794] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
9520:[   ScriptRuntime] [  LOG] [21:22:43.108] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 88 passed, 0 failed
9567:[    ScriptEngine] [ TRAC] [21:22:56.320] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
9658:[   ScriptRuntime] [  LOG] [21:22:58.562] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 88 passed, 0 failed
```

Staged DEV LSP summary (the source check before and after the edits also reported 0 errors/warnings):

```text
0 errors/warnings (7 info hidden: 4 unused field, 2 unused enum value, 1 unused function — --show-info to list) in /home/xertrov/.local/share/tm2020-multibox/compatdata-5/pfx/drive_c/users/steamuser/OpenplanetNext/Plugins/tm-mcp-pack-3d
```

No compile discrepancy between the game and the LSP.

## 2026-11-19 — Task 6: map epoch

- Files changed:
  - New `src/MapEpoch.as`: `EpochIdentity`, `EpochTracker` (pure seam), `NodAddress`, `ObserveIdentity`, `ReconcileWith`, `g_epoch`, `ReconcileEpoch`.
  - New `src/MapEpoch_Test.as`: the six brief tests plus `NodAddress_MatchesObjectAndKeepsRefCount`, `ObserveIdentity_MenuIsSafe` (live) and `Update_TicksStore` (live).
  - `src/TestKit.as`: 9 `Reg` lines only.
  - `src/Main.as`: a new `void Update(float dt)` that calls `Draw3D::ReconcileEpoch()` and then `Draw3D::g_store.Tick(Time::Now, Draw3D::MsToSec(dt))`. That is the first driver of the store's TTL and scene clocks (`Time::Now` is uint64 ms; `Tick(double nowMs, double deltaSec)`). Tool and export entries (Tasks 7, 9) and the publish tick (Task 7) still need to call `ReconcileEpoch()` first.
  - This file.
- Ran only on leased instance 5 (`TM_MCP_PORT=30500`), in the menu (no map loaded, no editor), Openplanet `1.29.14` (`6fd4200f`), game build `2026-02-03 03:51:19`, Draw3D `0.1.0` (unchanged). No loaded dependents.
- Design notes, for review:
  - **Identity.**
    - `Editor` when `GetApp().Editor` is non-null: `a` is the editor's address, `b` is `cast<CGameCtnEditorCommon>(Editor).Challenge`'s address, and `uid` is its `MapInfo.MapUid`.
    - Otherwise `Play` when `CurrentPlayground` or `RootMap` is non-null: `a` is `RootMap`'s address, `b` is 0, and `uid` is its MapUid.
    - Otherwise `Menu`, with everything zero.
    - Types checked in OpenplanetNext.json: `CGameCtnApp.RootMap/Editor/CurrentPlayground`, `CGameCtnEditorCommon.Challenge/PluginMapType`, `CGameEditorPluginMapMapType.IsSwitchedToPlayground`.
  - **Editor sub-mode.** `subMode` is set when the editor is not plainly editing: `CurrentPlayground` is non-null, `PluginMapType.IsSwitchedToPlayground` is true, or there is no challenge (for example a non-map `CGameCtnEditor`).
    - In a sub-mode, while the current identity is an Editor one, `Feed` keeps it, whatever the frame shows. The next plain-editing frame is compared again in full.
    - A sub-mode frame reached from Menu or Play is a new epoch. It is marked provisional, and the first plain-editing frame in the same editor address adopts its challenge without a new epoch. This covers a plugin reload mid test-drive.
    - Spec 04 asks for "editor → test → editor kept". I have not verified live that `Editor` stays non-null during a test-drive; that check is G5. If it goes null, the drive would read as `Play` and clear the epoch.
  - **Nod addresses.**
    - `Dev::SetOffset(const ?&in, uint, CMwNod@)` exists (OpenplanetCore.json). The handle is written into +0x8 of one scratch `CMwNod` (+0x0 vtable, +0x8 Id, +0x10 refcount, per E++ `research/2026-08-18-MwIds.md`), as in `tm-draw-tests/src/CreateMesh.as`, so no vtable is overwritten.
    - The slot is zeroed first and cleared through the nod overload with null before the saved word is restored, so refcounts balance whether or not that overload refcounts. The Dev calls are wrapped in try/catch.
    - `NodAddress_MatchesObjectAndKeepsRefCount` checks three things: `Reflection::GetRefCount` is unchanged over 17 calls, on a fresh nod and on `GetApp()`; `Dev::ReadUInt64(addr)` equals the nod's own vtable word; and two nods differ.
  - **Never throws.** `ObserveIdentity` returns null if anything throws, and `Feed(null)` changes nothing. `ReconcileWith` also syncs a store whose epoch differs: the store starts at 0 and the tracker at 1, so the first reconcile adopts epoch 1. `ReconcileEpoch` traces each change.
  - **Address reuse.** A map freed and reallocated at the same address with the same UID, with no intervening frame in another family, would not be detected. The Menu and editor-close transitions in between are what G5 relies on.

RED: tests and registrations against a signature-only stub (`Feed` always false, `NodAddress` 0, an empty family, a no-op `Update`). All 9 new tests failed:

```text
10109:[   ScriptRuntime] [  LOG] [21:46:23.256] [tm-mcp-pack-3d]  SELFCHECK BEGIN: tm-mcp-pack-3d, 97 registered
10198:[   ScriptRuntime] [ WARN] [21:46:25.818] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / EditorToTestToEditor_Keeps: Expected opening the editor to start epoch 2
10199:[   ScriptRuntime] [ WARN] [21:46:25.818] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / MenuSameMapReopen_Clears: Expected leaving to the menu to start epoch 2
10200:[   ScriptRuntime] [ WARN] [21:46:25.818] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / SameUidReloadNoMenu_Clears: same UID reloaded without a menu visit: expected Feed to return true, got false
10201:[   ScriptRuntime] [ WARN] [21:46:25.818] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / ReplacementUnsaved_Clears: replacement unsaved map in a new editor: expected Feed to return true, got false
10202:[   ScriptRuntime] [ WARN] [21:46:25.818] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / SameEditorNewChallenge_Clears: another challenge with the same UID: expected Feed to return true, got false
10203:[   ScriptRuntime] [ WARN] [21:46:25.818] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / TestDriveKeepsLastEditorIdentity: editor returned on another challenge: expected Feed to return true, got false
10204:[   ScriptRuntime] [ WARN] [21:46:25.818] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / NodAddress_MatchesObjectAndKeepsRefCount: Expected a non-zero address
10205:[   ScriptRuntime] [ WARN] [21:46:25.818] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / ObserveIdentity_MenuIsSafe: Expected family Menu in the menu, got '' (a 0x0000000000000000, b 0x0000000000000000)
10206:[   ScriptRuntime] [ WARN] [21:46:25.818] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Update_TicksStore: Expected 4 x Update(250) to advance exactly 1 s, got 0
10207:[   ScriptRuntime] [  LOG] [21:46:25.818] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 88 passed, 9 failed
```

GREEN: two fresh reloads, each 97/97. There were no Draw3D warnings or errors in the load sections, nor in about 10 s of menu frames after the second reload, with `Update` observing the identity every frame. The staged DEV tree digest (a sorted `sha256sum` listing excluding `bin/`, then SHA-256) is `8d16009f14560af22377a13cf8c2c7d0897bbd2a302ae136cb11a8ba45b0e6a8`.

```text
10312: [    ScriptEngine] [ TRAC] [21:50:02.827] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
10412: [   ScriptRuntime] [  LOG] [21:50:05.350] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 97 passed, 0 failed
10461: [    ScriptEngine] [ TRAC] [21:50:21.118] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
10561: [   ScriptRuntime] [  LOG] [21:50:23.554] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 97 passed, 0 failed
```

Staged DEV LSP summary. The source check before the edits, on the RED stub and after the edits each reported 0 errors/warnings, with no diagnostic in MapEpoch.as or Main.as.

```text
0 errors/warnings (6 info hidden: 3 unused field, 2 unused enum value, 1 unused function — --show-info to list) in /home/xertrov/.local/share/tm2020-multibox/compatdata-5/pfx/drive_c/users/steamuser/OpenplanetNext/Plugins/tm-mcp-pack-3d
```

No compile discrepancy between the game and the LSP.

## 2026-11-19 — Task 5 fix round 1

- Files changed:
  - `src/Clock.as`: the reduced step floor and the `once` arrival test now allow 1e-6, using the reviewer's two lines verbatim. The follow phase snaps to the nearest whole traversal when within 1e-6, and a `loop` exactly on a completed lap (`p ≥ 1`) shows the end, as `once` does at its arrival.
  - `src/Clock_Test.as`:
    - 5 new tests: `Reduced_SeekEnd_SpeedFollowWithDelay`, `Loop_SeekEnd_ShowsEnd`, `Follow_InOut_LoopAndPingpongPerTraversal`, `Follow_Loop_LargeTime`, `Pulse_PastFirstPeriod`.
    - `Follow_InOut_InverseRoundTrip` now checks the known values `E⁻¹(0.15625) ≈ 0.25` and `E⁻¹(0.25) = 0.5 − sin(π/18) ≈ 0.3263518`. It uses the literal arrival time 2.6945927 s instead of computing it with the function under test.
  - `src/TestKit.as`: 5 `Reg` lines.
  - `src/Scenes.as`: deleted the dead `MaxD`.
  - This file.
- Same lease: instance 5, `TM_MCP_PORT=30500`, Openplanet `1.29.14` (`6fd4200f`), Draw3D `0.1.0` (unchanged). Base `97dc4ab`, which includes the Task 6 commit `c68faaf`. No loaded dependents.
- Repro numbers (item 1):
  - 10 m path, `speedMps 12.5` gives `D = 0.8`. `delaySec 1.3` is the float 1.2999999523. At `seek t:1` the active time is 0.7999999999999998 and `a/step` is 3.999999999999999.
  - Before the fix, the reduced `once` and `pingpong` inOut followers showed `E(0.75) = 0.84375`. `startT 0.7` at its documented arrival (1.2 s, D 4) showed 0.95.
- Item 4 repro: `speedMps 11`, `delaySec 0.7` puts the phase at `t:1` at 1.0000000000000002, so a `loop` showed 2.2e-16 (the start). Exact laps (`t = 4, 8` at D 4) also showed the start; they now show the end, and `t = 4.4` gives 0.1.

RED: the 5 new tests against the unchanged Task 5 evaluators. The 3 coverage-only tests pass, and the 2 repro tests fail:

```text
10690:[   ScriptRuntime] [  LOG] [21:55:13.580] [tm-mcp-pack-3d]  SELFCHECK BEGIN: tm-mcp-pack-3d, 102 registered
10774:[   ScriptRuntime] [ WARN] [21:55:15.199] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Reduced_SeekEnd_SpeedFollowWithDelay: ball reduced at t:1: expected 1, got 0.84375
10775:[   ScriptRuntime] [ WARN] [21:55:15.200] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Loop_SeekEnd_ShowsEnd: loop at t:1 just past the wrap: expected 1, got 2.22045e-16
10793:[   ScriptRuntime] [  LOG] [21:55:15.923] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 100 passed, 2 failed
```

GREEN: two fresh reloads, each 102/102, with no Draw3D warnings or errors in the load sections. Staged DEV tree digest (sorted `sha256sum` listing excluding `bin/`, then SHA-256): `70ed0dc0eb71f5d7cc1df61e1f01108baecf5aa40a71cffc80962eed4cf0aff3`.

```text
10852:[    ScriptEngine] [ TRAC] [21:56:08.782] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
10957:[   ScriptRuntime] [  LOG] [21:56:11.126] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 102 passed, 0 failed
11003:[    ScriptEngine] [ TRAC] [21:56:17.237] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
11108:[   ScriptRuntime] [  LOG] [21:56:19.667] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 102 passed, 0 failed
```

Staged DEV LSP summary (the source check before and after the edits also reported 0 errors/warnings; the `MaxD` unused-function info is gone):

```text
0 errors/warnings (5 info hidden: 3 unused field, 2 unused enum value — --show-info to list) in /home/xertrov/.local/share/tm2020-multibox/compatdata-5/pfx/drive_c/users/steamuser/OpenplanetNext/Plugins/tm-mcp-pack-3d
```

## 2026-11-19 — Task 6 fix round 1

Addresses the Task 6 review and controller rulings R32 and R33 (spec 04 § Lifetimes, "Two editor refinements", commit `2f9f669`).

- Files changed:
  - `src/MapEpoch.as`.
  - `src/MapEpoch_Test.as`.
  - `src/TestKit.as`: the MapEpoch `Reg` lines only (one rename, two new).
  - This file.
- Ran only on leased instance 5 (`TM_MCP_PORT=30500`), in the menu, Openplanet `1.29.14` (`6fd4200f`), game build `2026-02-03 03:51:19`, Draw3D `0.1.0` (unchanged). No loaded dependents.
- Changes:
  1. **R32, first save keeps marks.** In the Editor family, if the editor and challenge addresses are unchanged, the old UID was empty, the new UID is not, and no reload was seen, `Feed` adopts the new UID without incrementing.
     - The last step of `SameEditorNewChallenge_Clears` is now kept, and a further step without a loading frame still clears.
     - New test `FirstSave_Keeps`. It covers a save, a later UID change, a different challenge or editor, a save after a test-drive, and Play never adopting.
  2. **R33, in-editor reload always clears.** `EpochIdentity` gains `reload`.
     - `ObserveIdentity` splits the sub-mode reasons. Playground or test-drive frames (`CurrentPlayground` or `IsSwitchedToPlayground`) and nested non-map editors (`common is null`) are swallowed as before.
     - A map editor with `Challenge is null` outside a playground is a reload frame.
     - A reload frame in the same editor sets `EpochTracker.reloading`. The next plain editing frame then increments even if `SameAs` holds, and the flag clears. The flag also disables the R32 adoption.
     - Exception: when an editor is first entered from Menu or Play, its opening load frames do not set the flag, so the open costs one increment, not two. This is covered in `MenuSameMapReopen_Clears`.
     - New test `ReopenSameMapSameEditor_Clears`: `Editor(E1,M1,uidA)` → reload → `Editor(E1,M1,uidA)` increments. It also covers reload disabling the first-save adoption, reload followed by a playground frame, test-drive and nested-editor frames never setting the flag, and another editor's loading frame.
     - `SameEditorNewChallenge_Clears` now has the null-challenge loading frame between challenges.
  3. **`ObserveIdentity_MatchesLiveState`** (renamed from `ObserveIdentity_MenuIsSafe`). It derives the family from `GetApp()`. In Play or Editor it asserts `a == NodAddress(RootMap or Editor)` and `b == NodAddress(challenge)`; in the menu it asserts zeros and no UID. The always-true `ReconcileEpoch() == 0` check is gone.
  4. **`NodAddress` exception path.** The catch now clears the slot through the nod overload with a null handle before the raw restore. The one exception is a slot that still holds a non-zero saved word, which means the zeroing never ran.
  5. **Per-frame allocation.** `ObserveIdentity` refills one reused `g_observed`. `EpochTracker.Adopt` stores a `Clone()`, so it copies only on change and never aliases the caller's object.
  6. **`Update_TicksStore`** now states that it advances every playing `g_store` scene by 1 s and reconciles the epoch, and that it must run only in the DEV self-check at load.
- **Correction to the Task 6 "Address reuse" note.**
  - A same-editor reopen that reuses the freed challenge's address is now detected, through the null-challenge loading frame (R33).
  - A heap-reused address can still go unnoticed if the game never shows an observable intermediate frame between the two maps: no Menu frame, no editor loading frame, and no editor close. That applies to Play to Play, and to an editor swap with no loading frame.
  - Whether the editor always shows a null-challenge frame during a reopen is unverified. G5 checks it.

RED: the new and changed tests, with only the `reload` field added to `EpochIdentity` and the tracker unchanged.

```text
11537:[   ScriptRuntime] [  LOG] [22:18:21.520] [tm-mcp-pack-3d]  SELFCHECK BEGIN: tm-mcp-pack-3d, 104 registered
11635:[   ScriptRuntime] [ WARN] [22:18:23.950] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / SameEditorNewChallenge_Clears: the new challenge saved under a UID: expected Feed to return false, got true
11640:[   ScriptRuntime] [ WARN] [22:18:23.950] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / FirstSave_Keeps: Expected the first save to keep epoch 1
11641:[   ScriptRuntime] [ WARN] [22:18:23.951] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / ReopenSameMapSameEditor_Clears: Expected the reopened map to start epoch 2
11642:[   ScriptRuntime] [  LOG] [22:18:23.951] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 101 passed, 3 failed
```

GREEN: two fresh reloads, each 104/104. There were no Draw3D warnings or errors in the load sections, nor in about 8 s of menu frames after the second reload. The staged DEV tree digest is `f20c59587b66f0ab6d760f063be330c763051fdd53569382f94a3648d22c7bc7`.

```text
11727:[    ScriptEngine] [ TRAC] [22:20:49.374] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
11834:[   ScriptRuntime] [  LOG] [22:20:51.749] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 104 passed, 0 failed
11881:[    ScriptEngine] [ TRAC] [22:20:58.509] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
11988:[   ScriptRuntime] [  LOG] [22:21:01.118] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 104 passed, 0 failed
```

Staged DEV LSP summary. The source checks before, on the RED tree and after each reported 0 errors/warnings, with no diagnostic in MapEpoch.as.

```text
0 errors/warnings (5 info hidden: 3 unused field, 2 unused enum value — --show-info to list) in /home/xertrov/.local/share/tm2020-multibox/compatdata-5/pfx/drive_c/users/steamuser/OpenplanetNext/Plugins/tm-mcp-pack-3d
```

No compile discrepancy between the game and the LSP.

## 2026-11-19 — Task 16a: clip tool

- Implemented the clip catalog, camera scheduler, window capture, poster and evidence generation. The 14 gallery recipes are marked `todo` for Task 16. Game-free tests cover catalog validation, scheduling, ffmpeg arguments, short clips, teardown on failure or interrupt, and dry-run.
- `python3 tools/clip.py record smoke-menu --out /tmp/d3clips` on lease `l5-1795070278`, instance 5, port `30500`, X window `190840835`: **1920×1080, 60 fps (60/1), 180 decoded frames, 90 unique frames** (`mpdecimate`), 3.000 s, no warnings. An output-duration cap keeps CFR conversion from extending the requested clip (the first run produced 182 frames).
- `python3 tools/clip.py frames /tmp/d3clips/smoke-menu.mp4 --n 3 --out /tmp/d3clips/smoke-menu-frames` produced three non-empty JPEGs. The 960×540 poster shows the Trackmania main menu. The stock `SetEditorCamera` probe returned `NOT_IN_EDITOR`; the CLI's bridge adapter reported `ok=false`, `editor not available` despite transport `ok=true`. No game was restarted or stopped; moving camera and Draw3D recipes were not tested live.
- `pytest tools/test_clip.py -q`: 21 passed. Full host `pytest -q`: 30 passed. No AngelScript edited.

## 2026-11-20 — Task 16a fix round 1

- Capture now defers SIGINT while spawning ffmpeg and starting the worker; cleanup reaps the encoder and joins the worker before SIGINT-protected teardown. Camera calls use a configurable 5 s timeout and are killed and reaped when capture stops. Overdue moves are skipped in favour of the latest due update; issuing fewer than 90% returns 3 with `camera_lag`.
- The sidecar is published before poster extraction. Poster failures add `poster_failed` without changing the exit code; frame sampling removes stale target JPEGs before extraction. Identity preflight compares the bridge's reported bound port with the listener owner and the game/Wine process IDs from `tmc status -i <instance> --json`; a failed preflight sends no tool calls.
- Live `smoke-menu` on instance 5, window `190840835`: **1920×1080, 60 fps (60/1), 180 decoded frames, 72 unique frames**, 3.000 s, no warnings. `identity.checked=true`; wanted, override and bound port all `30500`; game PID `3734302`; Wine server and listener PID both `3728802`. `cameraCalls` scheduled/issued/ok/skipped: `0/0/0/0`. Poster and three non-empty sample JPEGs verified under `/tmp/d3clips`. No game stopped or restarted; camera motion was exercised in host tests only.
- `pytest tools/test_clip.py -q`: 36 passed. Full host `pytest -q`: 45 passed.

## 2026-11-20 — Task 16a fix round 2

- One recording-wide SIGINT handler sets a flag before preflight and is restored after cleanup. Interrupts return 130 and do not cut short teardown. Setup and teardown bridge subprocesses run in separate sessions so terminal Ctrl-C cannot kill them directly.
- Camera calls count as issued only after spawn. Capture stops scheduling new moves and waits for any in-flight call; only a timeout kills the camera CLI. Before teardown it waits `--settle-s` (default 2 s). The sidecar records `camera_call_timeout` and warns that the game-side coroutine may still be running; the delay cannot guarantee completion.
- Host tests cover SIGINT during setup, teardown and ffmpeg spawn, skipped-before-spawn accounting, in-flight completion after stop, and timeout settlement before teardown. `pytest tools/test_clip.py -q`: 37 passed. Full host `pytest -q`: 46 passed.
- Live `smoke-menu` on instance 5, port `30500`, X window `190840835`: **1920×1080, 60 fps (60/1), 180 decoded frames, 104 unique frames**, 3.000 s, no warnings. Identity verified (game PID `3734302`, Wine server/listener PID `3728802`); camera scheduled/issued/ok/skipped `0/0/0/0`. Verified the poster and three non-empty sample JPEGs under `/tmp/d3clips`. No game stopped or restarted; moving camera tested on the host only.

## 2026-11-20 — Task 16a fix round 3

- SIGINT now only assigns a flag. The main thread checks it at phase boundaries and during the timed encoder wait, then prints the interrupt notice once outside the handler. Teardown still runs to completion.
- An interrupted recording publishes the bridge call log, camera counts, and warnings without requiring a usable MP4. A camera timeout retains `camera_call_timeout` and the game-side race note. The CLI exits 130; `mediaPublished: false` indicates that no new MP4 or poster was published.
- RED: two SIGINTs with event locks held deadlocked in the timeout-guarded test; the interrupted camera-timeout test found no sidecar. GREEN: `pytest tools/test_clip.py -q`: 39 passed; full `pytest -q`: 48 passed.
- Live `smoke-menu`, instance 5, port `30500`: 1920×1080, 60 fps, 180 decoded frames, 81 unique frames, no warnings. Identity check passed; all four camera counters were zero. Verified three non-empty sample JPEGs. No game stopped or restarted.

## 2026-11-19 — Task 7: camera and snapshot

- `Camera3D.as`: `CamSnap`, `ReadCamera` (copied from `Openplanet/Plugins/Camera/Main.as`), `CamFromValues` (the test seam), `ProjectCam` (Camera/Impl.as convention, `w < 0` in front, `w == 0` invalid), and `WireMatrix` (`-vp`, spec 03 order). `dir` is derived from `vp` (the clip-x and clip-y rows) and tested to project to the viewport centre with `w < 0`. `pxScale = viewport.w / 1080`.
- `Frame.as`: `EvalObj`, `FrameSnapshot`, `BuildSnapshotWith(cam, nowMs[, car])`, `BuildSnapshot`, `g_snap`, `g_lastDrawnSnap`, `PublishLoop` (started in `Main()` in `UpdateSceneEngine`) and a `Publish()` stub. Anchors resolve in dependency order (object, `top`, `start`/`end`/`t`, point, car with world or car frame). Follow pose, reveal, dash phase and pulse come from `Clock.as`. Snapshots and `EvalObj`s are pooled, and path bounds are cached per `PathGeom`.
- States use spec 05's names (`onscreen`, `partial`, `offscreen`, `behind`, `tooSmall`, `hidden`, `anchorUnavailable`, `noCamera`), plus `beyondMaxDistance` for callouts. The brief's `ok` is `onscreen`.
- Fade: per spec 05 § CreateScene, only `CloseScene` (single and `all`) calls `Draw3D::FadeOut`. TTL expiry, epoch changes and owner loss remove marks at once, so `Tick` and `OnEpoch` are unchanged. Ghosts keep their last `EvalObj`s and fall linearly to 0 over `fade` (rounded to whole ms). `fade: 0` removes at once. Scenes also fade in over `fade` from their first snapshot.

RED: the four new files with compile-only stubs and 11 new `Reg` lines.

```text
14264:[    ScriptEngine] [ TRAC] [00:28:49.793] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
14266:[   ScriptRuntime] [  LOG] [00:28:49.796] [tm-mcp-pack-3d]  SELFCHECK BEGIN: tm-mcp-pack-3d, 115 registered
14371:[   ScriptRuntime] [ WARN] [00:28:52.335] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / NativeAndCameraAgree: Expected the fixed camera to be ok
14372:[   ScriptRuntime] [ WARN] [00:28:52.335] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / WSignsOpposite: Camera w should be negative in front, front 0: 1
14373:[   ScriptRuntime] [ WARN] [00:28:52.335] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / WZeroInvalid: Test setup: expected w = 0 exactly, got 1
14374:[   ScriptRuntime] [ WARN] [00:28:52.335] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / CamDir_ProjectsToViewportCentre: dir length: expected 1, got 0
14375:[   ScriptRuntime] [ WARN] [00:28:52.336] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Snapshot_NoCameraIsSafe: Expected 6 evaluated objects, got 0
14376:[   ScriptRuntime] [ WARN] [00:28:52.338] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Anchor_ChainResolvesInOrder: Expected 'ball' in the snapshot for selfcheck-frame-chain
14377:[   ScriptRuntime] [ WARN] [00:28:52.338] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / CarAnchor_NoCar_AnchorUnavailable: Expected 'tag' in the snapshot for selfcheck-frame-car
14378:[   ScriptRuntime] [ WARN] [00:28:52.339] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / FadeOnClose_KeepsLastStateForFade: Bad test JSON: ... 'center':[-nan(ind),...] (stub camera)
14379:[   ScriptRuntime] [ WARN] [00:28:52.339] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / TooSmall_BelowOnePx: Bad test JSON: ... (stub camera)
14380:[   ScriptRuntime] [ WARN] [00:28:52.339] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Callout_BeyondMaxDistance: Bad test JSON: ... (stub camera)
14381:[   ScriptRuntime] [ WARN] [00:28:52.339] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Classify_BehindOffscreenPartialHidden: Bad test JSON: ... (stub camera)
14382:[   ScriptRuntime] [  LOG] [00:28:52.339] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 104 passed, 11 failed
```

The first implementation run failed to compile in game. The LSP had reported 0 errors on `CDx11Viewport@ viewport = app.Viewport`, but the game said: `Camera3D.as (77, 39) : ERR : Can't implicitly convert from 'CHmsViewport@&' to 'CDx11Viewport@'.` I replaced it with `auto`. The next run was 114/115 (log line 14888): a ghost ended at alpha 1.2e-8 because `0.2f × 1000` is not 200. Fade durations are now rounded to whole ms.

GREEN: two fresh reloads, each 115/115. There were no Draw3D warnings or errors after the second load, with the publish loop running in the menu (no camera). The staged DEV tree digest (sorted `sha256sum` listing excluding `bin/`, then SHA-256) is `e2c773d9bd18ddd7e0b5f1cdc023912ea0d117883d2b7552fb3b7d791a53874f`.

```text
14944:[    ScriptEngine] [ TRAC] [00:46:07.551] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
15062:[   ScriptRuntime] [  LOG] [00:46:10.102] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 115 passed, 0 failed
15116:[    ScriptEngine] [ TRAC] [00:46:27.212] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
15234:[   ScriptRuntime] [  LOG] [00:46:29.952] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 115 passed, 0 failed
```

Staged DEV LSP summary:

```text
0 errors/warnings (5 info hidden: 3 unused field, 2 unused enum value — --show-info to list) in /home/xertrov/.local/share/tm2020-multibox/compatdata-5/pfx/drive_c/users/steamuser/OpenplanetNext/Plugins/tm-mcp-pack-3d
```

Files changed: `src/Camera3D.as`, `src/Frame.as`, `src/Camera3D_Test.as`, `src/Frame_Test.as` (new); `src/TestKit.as` (11 `Reg` lines); `src/Main.as` (the `StartWithRunContext` line); `src/Scenes.as` (two `FadeOut` calls in `Close`).

## 2026-11-20 — Task 16a fix round 4

- Records to `.partial.*` and publishes the media before the final JSON on exit 0 or 3. Failed or interrupted runs keep the previous outputs, write `<id>.failed.json`, and remove partial media. A failed final rename rolls back earlier media renames.
- Camera counters and warnings survive encoder errors, including `camera_call_timeout` and its teardown-race note, with or without SIGINT.
- `pytest tools/test_clip.py -q`: 46 passed. Full `pytest -q`: 55 passed. No AngelScript edited.
- Live `smoke-menu`, instance 5 / port 30500, X window `190840835`: **1920×1080, 60 fps (60/1), 180 decoded frames, 92 unique frames**, 3.000 s, no warnings, camera counters `0/0/0/0`. Exit 0; final MP4, JPEG, and JSON verified under `/tmp/d3clips`, with no `.partial.*` files. No game stopped or restarted.

## 2026-11-20 — Task 16a fix round 5

- `record` holds a non-blocking exclusive `flock` on `/tmp/d3clip-instance-<N>.lock` from before preflight through output cleanup. A competing recording exits 4 without touching outputs; dry runs do not lock. Staged outputs use a unique `.partial-<run-id>.*` name per run.
- `pytest tools/test_clip.py -q`: 49 passed. Full `pytest -q`: 58 passed. Tests cover contention without output changes, release after successful and failed runs, and distinct staging names.
- Live `smoke-menu`, instance 5 / port 30500, X window `190840835`: **1920×1080, 60 fps (60/1), 180 decoded frames, 119 unique frames**, 3.000 s, no warnings, camera counters `0/0/0/0`. Exit 0; final MP4, JPEG, and JSON verified under `/tmp/d3clips`, with no partial files. No game stopped or restarted.

## 2026-11-20 — Task 7 fix round 1

Review of `0a519d6` (`task-7-fix-1.md`): 4 Important, 4 Minor. Public names and fields of `CamSnap`, `EvalObj`, `FrameSnapshot`, `ProjectCam`, `WireMatrix`, `g_snap`, `g_lastDrawnSnap` and the `kSt*` constants are unchanged. Fields were only added. Only `src/Frame.as`, `src/Camera3D.as`, their tests, and new `Reg` lines in `src/TestKit.as` changed.

- **1. Ghosts no longer mutate published snapshots.** The ghost list keeps its own `EvalObj`s and is never published. Each build takes pool slots and copies the ghost state into them (`EvalObj.CopyFrom`, `CopyGhosts`). Test: `Ghost_PublishedSnapshotUnchanged`.
- **2. Motion.** Only `scene.motion == "reduced"` quantises. The *Reduce motion* setting is only the create-time default (spec 04 § Motion rules). Test: `Motion_ExplicitNormalIgnoresSetting`.
- **3. Classification.**
  - (a) A bound crossing the near plane is first tested against the four frustum side planes in camera space, and is `offscreen` when wholly outside.
  - (b) World geometry beyond the far plane is `offscreen`, and geometry crossing it is `partial`. Callouts are exempt, since they are drawn on screen.
  - (c) When projection fails (`w == 0`, or `w > 0` for a point in front) the state is `behind`. A non-finite `w` is `noCamera`. The pixels are never used.
  - (d) The new `radiusPxX` and `radiusPxY` come from the projection's `xx` and `yy` and the viewport's width and height. `radiusPx` is their maximum.
  - Tests: `Classify_NearPlaneSidesAndFar`, `Classify_ProjectFailureIsNotDrawn`, `Classify_AspectRadii`.
- **4. Retention.**
  - Ghosts are capped by the live-object budget (`kMaxObjectsTotal − g_store.TotalObjects()`), dropping the oldest first. Ghost count plus live objects never exceeds 4096.
  - Pool slots at or beyond `used` are `Reset()` after each build.
  - Path bounds are cached per scene (`createdSeq`). Scenes not evaluated in a build are evicted after that build, and a changed revision drops the bounds of removed paths.
  - Tests: `Retention_PathRecreateBounded` (20 close/recreate cycles of a 2000-point path), `Ghosts_CappedByObjectBudget`.
- **5. Callout distance.** The state stays spatial. New fields are `EvalObj.beyondMaxDistance` (bool) and `EvalObj.distanceM`. `kStBeyondMaxDistance` stays defined but is no longer assigned to `state`. Task 8's `CalloutDisplayState` should read `e.beyondMaxDistance`. Test: `Callout_BeyondMaxDistance`, updated.
- **6. Close fade start.** The fade is stamped in `FadeOut()` with the store's time (`g_store.nowMs`, or `Time::Now` before the first tick). Test: `FadeOnClose_KeepsLastStateForFade`, updated to close at 1550 and expect 0.6 at 1600.
- **7. Camera selection.** `CurrentCamera()` uses `Camera::GetCurrent()` and falls back to the viewport scan (`ScanCamera`, the dependency's `FindCurrentCamera`). The dependency's camera is null until its first `RenderEarly`, while the viewport scan may already find one. Test: `ReadCamera_LiveIsSafe` logs which source it used.
- **8. Hot path.**
  - Each pool slot owns one `CamSnap` (`ReadCameraInto` / `FillCam`).
  - Path bounds are cached per scene and id.
  - The anchor id index is built once per scene revision (`SceneIds`).
  - The camera is read only when a scene is visible or a ghost is fading.
- `EvalObj.color` stays sRGB, exactly `o.color` (controller ruling), and is now commented as such.

Concurrency: while the fixes were written, the shared working tree did not compile because of Task 8's in-progress `src/Callouts.as` (`VectorStroke`, `VectorAlpha` and similar not yet defined). Per the note, I waited from 01:22 rather than editing their files. My changes alone, on a clean `HEAD` copy with only my four files and `Reg` lines, checked at 0 errors/warnings.
At 01:36 the shared tree compiled under the LSP, but the game rejected Task 8's `src/Vector.as` at (223, 38) and (228, 35). RED and GREEN were therefore run from an isolated copy, `my-plugins/.task7-iso`: `HEAD` plus only this round's four files and its `Reg` lines, staged to the same `tm-mcp-pack-3d` plugin folder on instance 5 / port 30500. The game stayed in the MapEditor throughout. The next Task 8 staging replaces that copy.

RED: the new and changed tests, with `Frame.as` and `Camera3D.as` as committed in `0a519d6` plus compile-only stubs (the new fields, `ScanCamera`, `BoundsCacheSize`, `GhostObjectCount`). `ReadCamera_LiveIsSafe` passes under the stub, which reports no camera.

```text
16613:[    ScriptEngine] [ TRAC] [01:37:50.191] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
16615:[   ScriptRuntime] [  LOG] [01:37:50.193] [tm-mcp-pack-3d]  SELFCHECK BEGIN: tm-mcp-pack-3d, 123 registered
16727:[   ScriptRuntime] [ WARN] [01:37:52.763] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / FadeOnClose_KeepsLastStateForFade: ghost alpha 50 ms after the close: expected 0.6, got 0.8
16729:[   ScriptRuntime] [ WARN] [01:37:52.765] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Callout_BeyondMaxDistance: 'far': expected state onscreen, got beyondMaxDistance
16733:[   ScriptRuntime] [ WARN] [01:37:52.766] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Ghost_PublishedSnapshotUnchanged: Expected each snapshot to hold its own ghost copy
16734:[   ScriptRuntime] [ WARN] [01:37:52.767] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Motion_ExplicitNormalIgnoresSetting: normal under the setting x: expected 3.25, got 2.5
16735:[   ScriptRuntime] [ WARN] [01:37:52.768] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Classify_NearPlaneSidesAndFar: 'nearSide': expected state offscreen, got partial
16736:[   ScriptRuntime] [ WARN] [01:37:52.768] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Classify_AspectRadii: horizontal radius: expected 68.5511, got 0
16737:[   ScriptRuntime] [ WARN] [01:37:52.768] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Classify_ProjectFailureIsNotDrawn: w = 0: expected behind, got partial
16738:[   ScriptRuntime] [ WARN] [01:37:52.792] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Retention_PathRecreateBounded: Cycle 0: expected no cached bounds without a live path, got 999
16739:[   ScriptRuntime] [ WARN] [01:37:53.400] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Ghosts_CappedByObjectBudget: Expected 1..4096 ghost objects, got 99999
16740:[   ScriptRuntime] [  LOG] [01:37:53.401] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 114 passed, 9 failed
```

GREEN: two fresh reloads, each 123/123, in the MapEditor with a live camera. `ReadCamera` used `Camera::GetCurrent()` (both it and the scan found a camera) and projected `pos + dir × 10` to the viewport centre. There were no Draw3D warnings or errors after the second load. The staged DEV tree digest (sorted `sha256sum` listing excluding `bin/`, then SHA-256) is `4a4a6b0018bd53f029c14cde60152eaa85b3d68d7afe579dfb7728950f1575a1`.

```text
16794:[    ScriptEngine] [ TRAC] [01:38:10.045] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
16912:[   ScriptRuntime] [  LOG] [01:38:12.436] [tm-mcp-pack-3d]  ReadCamera live: ok=true Camera::GetCurrent=set scan=set
16921:[   ScriptRuntime] [  LOG] [01:38:13.575] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 123 passed, 0 failed
16973:[    ScriptEngine] [ TRAC] [01:38:26.885] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
17091:[   ScriptRuntime] [  LOG] [01:38:29.125] [tm-mcp-pack-3d]  ReadCamera live: ok=true Camera::GetCurrent=set scan=set
17100:[   ScriptRuntime] [  LOG] [01:38:30.213] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 123 passed, 0 failed
```

Staged DEV LSP summary (the isolated tree):

```text
0 errors/warnings (6 info hidden: 4 unused field, 2 unused enum value — --show-info to list) in /home/xertrov/.local/share/tm2020-multibox/compatdata-5/pfx/drive_c/users/steamuser/OpenplanetNext/Plugins/tm-mcp-pack-3d
```

Files changed: `src/Frame.as`, `src/Camera3D.as`, `src/Frame_Test.as`, `src/Camera3D_Test.as`, and `src/TestKit.as` (8 `Reg` lines).

## 2026-11-20 — Task 8: NanoVG vector fallback and callouts

- Baseline `openplanet-lsp check` (release and `-D DEV`): 0 errors/warnings. Live verification targets only lease `l5-1795070278`, instance 5 / port 30500 (`OPENPLANET_DIR=~/tm-instances/running/tm5-lease/openplanet TM_MCP_PORT=30500 bash tools/run-plugin-tests.sh`).
- LSP/game gap: in the initial RED stub, LSP accepted `bool ClipSegmentCam(vec3 &inout a, vec3 &inout b, CamSnap@ c)`, but the game at 00:53:08 reported `Vector.as (3, 30)` and `(3, 45) : ERR : Only object types that support object handles can use &inout. Use &in or &out instead`. The live signature uses two `const vec3 &in` inputs and two `vec3 &out` outputs instead.
- RED (`/tmp/draw3d-task8-red.log`): fresh `Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)` at 00:53:42.787, clean staged LSP, and at 00:53:45.049:

  ```text
  SELFCHECK FAIL: tm-mcp-pack-3d / Wrap_Boundaries: 33-character word: expected '12345678901234567890123456789012|X', got '12345678901234567890123456789012X'
  SELFCHECK FAIL: tm-mcp-pack-3d / PinnedCorner_FixedByPoint: right edge is pinned: expected 720, got 250
  SELFCHECK FAIL: tm-mcp-pack-3d / Auto_TriesNEFirst: NE nearest corner x: expected 550.912, got 500
  SELFCHECK FAIL: tm-mcp-pack-3d / DisplayTable: onscreen/hide/auto: expected shown, got hiddenAnchor
  SELFCHECK FAIL: tm-mcp-pack-3d / SegmentCrossingNear_Clipped: crossing segment must survive
  SELFCHECK FAIL: tm-mcp-pack-3d / PolygonBehind_Empty: polygon entirely behind the camera must be empty
  SELFCHECK FAIL: tm-mcp-pack-3d / SphereCenterBehind_Culled: sphere whose centre is behind the near plane must not draw
  SELFCHECK SUITE: tm-mcp-pack-3d, 115 passed, 7 failed
  ```

- LSP/game gaps after RED: `Vector.as (223, 38) : ERR : Can't find unambiguous implicit conversion to make both expressions have the same type`; `Vector.as (228, 35) : ERR : Can't implicitly convert from 'vec4' to 'vec3&'.` Box direction transforms now explicitly multiply a `vec4` with w = 0 and take its xyz. An initial GREEN run also logged `Callouts.as (90, 35) : WARN : Float value truncated in implicit conversion to integer` for the fade clamp. Float bounds fixed it.
- The controller confirmed that the actual snapshot stores sRGB; NanoVG uses that directly. Only the native packet producer linearizes. `Frame.as` and `Camera3D.as` are unchanged by Task 8.
- GREEN (`/tmp/draw3d-task8-green-{1,2}.log`): two fresh closure-aware reloads with no loaded dependents. To avoid concurrent edits, the source was an isolated copy of `c883584` plus only Task 8's changes. Build verified exact staged source and manifest. Staged digest: `99e03b267fe8578ed5ea989d4d37589bb070960b2b51179ac25e215d421eeac8`. Source release check and both staged DEV `openplanet-lsp check` runs reported 0 errors/warnings; the game reported no compile diagnostics in the final runs. The eight extra passing tests since RED are from Task 7's first review round.

  ```text
  01:48:05.113  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
  01:48:08.385  SELFCHECK SUITE: tm-mcp-pack-3d, 130 passed, 0 failed
  01:48:19.371  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
  01:48:22.834  SELFCHECK SUITE: tm-mcp-pack-3d, 130 passed, 0 failed
  ```

- Visual smoke: `/tmp/draw3d-task8.png`, 1920×1080 window capture (`wid=190840835`, `pid=3734302`, file time `2026-11-20 01:44:41 +1100`). Blank daytime stadium editor, game `2026-02-02_17_51`, Openplanet `1.29.14`, vector mode, seven-object `task8-smoke` scene revision 1. Camera position `(768,161.073,398.448)`, direction `(0,-0.382683,0.92388)`, FOV 60°, viewport `(0,0,1920,1080)`; internal render scale not recorded. Staged smoke digest: `f587ce87af5b6075c06b0b9554280991d64c05a827c5be1b48a7d9e94c8206c5` (includes the temporary DEV fixture, removed before the final reruns). The image shows a translucent cyan box, a shaded green sphere, a magenta ring and outlined tube, an amber path with dark chevrons and an arrowhead, a readable two-line pinned label with an outlined leader to the sphere, and a right-edge chip with the arrow pointing off-screen. The state transition timing, CPU budget and native/vector parity were not measured by this still capture. Returned to Menu and verified it with `GetMode`; no game was stopped or restarted.

## 2026-11-20 — Task 7 fix round 2

Re-review of `c883584` (`task-7-fix-2.md`): items 1, 2, 5, 6 and 7 fixed. Items 3, 4 and 8 were partial, via three findings. Public names and fields are unchanged; `SeqKey` stays because `Callouts.as` uses it. Only `src/Frame.as`, `src/Frame_Test.as` and three new `Reg` lines in `src/TestKit.as` changed.

- **Ghost cap at a full store.** `FadeOut` runs in `Close` before the scene is removed, so capping there counted the closing scene's own objects as live. At 4,096 live objects that dropped a valid fade. `FadeOut` no longer caps. `CopyGhosts` caps on the next build, when the closed scene is gone. Test: `Ghost_FullStoreCloseFades` fills the store to 4,096, closes a scene with `fade: 2`, and expects all its objects as ghosts with the snapshot at exactly 4,096.
- **Minimum pixel radius before culling.** `Classify` now runs behind → far plane → near-plane crossing (side planes in camera space, `offscreen` or `partial`) → project → pixel radii with `minRadiusPx × pxScale` → viewport test. A bound in front of the near plane is culled only by its pixel radii, minimum included. A failed projection keeps `behind` or `noCamera` in every branch. Tests: `Classify_MinRadiusBeforeSides` (a 0.05 m ball 1 km away with `minRadiusPx 4`, centred 2 px outside the viewport, is `partial`; 6 px outside is `offscreen`) and `Classify_ProjectFailureIsNotDrawn`, extended to the side-plane case.
- **Per-frame allocation.**
  - The three string-keyed dictionaries (fade-in times, path bounds, id indexes) are replaced by one `SceneCache` per scene in `g_caches`, sorted by `createdSeq` (`uint64`).
  - Each build walks it with the store's scenes, which are in `createdSeq` order, so lookup is a cursor compare. Entries of scenes that have left the store are removed by the same walk. There are no key arrays and no string formatting.
  - The id index lives on the scene's cache and is rebuilt only when the revision or object count changes. Path bounds are dropped per scene once per revision.
  - Test: `Cache_IdIndexStableAcrossBuilds` checks two builds give the same index handle, a new revision gives a new index whose anchor follows the change, and after a close there are no more caches than live scenes.

Concurrency: Task 8 was running its final GREEN reloads on instance 5. I edited and LSP-checked only, sent the controller "ready to stage", and staged nothing until the go-ahead.

RED and GREEN ran from the isolated copy `my-plugins/.task7-iso`, staged to instance 5 / port 30500 after the controller's go. That copy is `HEAD` (`c883584`) plus this round's `Frame.as`, `Frame_Test.as` and three `Reg` lines.

RED: the new and extended tests, with `Frame.as` as committed in `c883584` plus compile-only stubs (`IdIndexOf`, `SceneCacheCount`).

```text
18094:[    ScriptEngine] [ TRAC] [01:49:07.301] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
18096:[   ScriptRuntime] [  LOG] [01:49:07.302] [tm-mcp-pack-3d]  SELFCHECK BEGIN: tm-mcp-pack-3d, 126 registered
18218:[   ScriptRuntime] [ WARN] [01:49:09.566] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Classify_ProjectFailureIsNotDrawn: side, w = 0: expected behind, got offscreen
18221:[   ScriptRuntime] [ WARN] [01:49:11.126] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Ghost_FullStoreCloseFades: Expected 512 ghost objects after the close, got 0
18222:[   ScriptRuntime] [ WARN] [01:49:11.138] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Classify_MinRadiusBeforeSides: edge min radius: expected 4, got 0
18223:[   ScriptRuntime] [ WARN] [01:49:11.149] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Cache_IdIndexStableAcrossBuilds: Expected an id index after the first build
18224:[   ScriptRuntime] [  LOG] [01:49:11.149] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 122 passed, 4 failed
```

GREEN: two fresh reloads, each 126/126, with a live camera (`Camera::GetCurrent()`). There were no Draw3D warnings or errors after the second load. The staged DEV tree digest (sorted `sha256sum` listing excluding `bin/`, then SHA-256) is `b2904cbeb51d9861144d918da4b6ecf487c7e9535c6ba3cf58bc5bb7d9b07c3d`.

```text
18276:[    ScriptEngine] [ TRAC] [01:49:23.370] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
18406:[   ScriptRuntime] [  LOG] [01:49:27.378] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 126 passed, 0 failed
18456:[    ScriptEngine] [ TRAC] [01:49:35.044] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
18586:[   ScriptRuntime] [  LOG] [01:49:39.071] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 126 passed, 0 failed
```

Staged DEV LSP summary (the isolated tree):

```text
0 errors/warnings (7 info hidden: 4 unused field, 2 unused enum value, 1 unused function — --show-info to list) in /home/xertrov/.local/share/tm2020-multibox/compatdata-5/pfx/drive_c/users/steamuser/OpenplanetNext/Plugins/tm-mcp-pack-3d
```

Before committing, Task 8 landed `836ac92` on top of `c883584`; it touched neither `Frame.as` nor `Frame_Test.as`. One more fresh reload of the combined tree (`836ac92` plus this round's three files) passed 133/133, with LSP 0 errors/warnings:

```text
18658:[    ScriptEngine] [ TRAC] [01:50:47.481] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
18795:[   ScriptRuntime] [  LOG] [01:50:51.485] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 133 passed, 0 failed
```

Files changed: `src/Frame.as`, `src/Frame_Test.as`, and `src/TestKit.as` (3 `Reg` lines).

## 2026-11-20 — Task 11a: AngelScript frame packet producer

Scope: snapshot tessellation, exact wire encoding, and the canonical golden cross-check. Submission and native draw integration are outside this checkpoint. Baseline source LSP: 0 errors/warnings.

RED, instance 5 / bridge 30500: exact staged source, 0 LSP errors/warnings, fresh clean game compile; 133 passed, 11 failed. Every new test failed because the writer returned 0 bytes, not because its fixture failed.

First GREEN attempt aborted at Openplanet’s 30 s watchdog in `Tessellator::Vertex`, in the oversized tube of `Budget_WholeObjectsOnly` (`Openplanet.log` lines 20847–20860). R51: count each eligible object against the admitted prefix before emission; dashed tubes use an early lower-bound rejection followed by an exact interval/span/cap count for candidates still eligible. A DEV test compares all record counts to the wire; the oversized test also asserts preflight rejection and a sub-second write.

Second GREEN attempt: staged-byte comparison and DEV LSP clean; Openplanet compiled and reached 135 PASS lines (the 133 baseline checks, layout, and golden). **Correction (fix round 1): the game crashed here; this was not a bridge timeout.** Instance 5 crashed in `Openplanet.dll` at 02:18:12 local: a write to unmapped `0x11A20000` with `rdx = 0x4B503344` (the "D3PK" packet magic), i.e. the packet header written into a freed `Dev::Allocate` block. The staged build still had `~PacketWriter() { Dev::Free(buf); }`, and the garbage collector ran it (earlier log lines show frees attributed to other plugins and "Unfreed allocation … releasing now"). See the controller's INCIDENT ledger entry and `~/src/openplanet/research/tm2020/draw3d-crash-2026-11-20/`. Last entries are `Openplanet.log:21817–21818` (golden digest and test PASS). No further staging was attempted. Packet memory release now runs explicitly in the allocating plugin context, not from a garbage-collected destructor; final DEV/release LSP checks were clean. The remaining live GREEN checks are not verified.

Golden from instance 5 `PluginStorage/tm-mcp-pack-3d/canonical.packet`: identical across both partial GREEN runs; game SHA and `sha256sum -c` agree (`4821e40a0bf7d8f3dd0f23a5591ff51bad8c7ad6e478b670b175b84651e27f90`). Ran the native-lane `native/justfile` packet test command with its unmodified binaries and `wine-test.sh` copied into a private scratch prefix under this worktree, with the four arguments `C:\draw3d_packet.exe C:\current.dll C:\d3d11.dll C:\dxgi.dll C:\canonical.packet` (the executable is the program; golden is its fourth argument). The native worktree was not modified.

```text
golden C:\canonical.packet: 22160 bytes, seq 42, solid 672, translucent 36 in 1 ranges, strokes 166, dashes 0
decode_golden_if_present PASS
PASSED: 1016 checks, 0 failed
```

## 2026-11-20 — Task 7 fix round 3

Re-review 2 of `5065581`: the three round-2 items are fixed, and earlier items 3 and 8 are closed. One Important finding remained. Revision pruning of a scene's cache ran only inside `EvalScene`, which skips hidden scenes, so the `PathGeom`s of paths removed from a hidden scene stayed referenced by the bounds cache until the scene was shown or closed.

- The cache walk in `FinishSnapshot` now calls `PruneSceneBounds` for every scene, visible or hidden, before the visibility check. It is one integer compare per scene when nothing changed. Nothing else is evaluated for a hidden scene.
- On a new revision, `PruneSceneBounds` also drops an id index built for an older revision; `EvalOf` rebuilds it on the next object anchor.
- Test: `Cache_HiddenSceneDropsRemovedPaths`. A scene with a 2,000-point path and an anchored callout is built, hidden, built again, then has its path removed. The next build evaluates nothing for it, caches no bounds, and drops the stale id index.

Files changed: `src/Frame.as`, `src/Frame_Test.as`, and `src/TestKit.as` (1 `Reg` line).

RED and GREEN ran from the isolated copy `my-plugins/.task7-iso` (`HEAD` `5065581` plus this round's files), staged to instance 5 / port 30500 after the controller's go. RED is the new test against `Frame.as` as committed in `5065581`:

```text
18907:[    ScriptEngine] [ TRAC] [01:54:21.810] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
18909:[   ScriptRuntime] [  LOG] [01:54:21.812] [tm-mcp-pack-3d]  SELFCHECK BEGIN: tm-mcp-pack-3d, 134 registered
19037:[   ScriptRuntime] [ WARN] [01:54:25.860] [tm-mcp-pack-3d]  SELFCHECK FAIL: tm-mcp-pack-3d / Cache_HiddenSceneDropsRemovedPaths: Expected no bounds for the removed path, got 1
19045:[   ScriptRuntime] [  LOG] [01:54:25.861] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 133 passed, 1 failed
```

GREEN: two fresh reloads, each 134/134, with no Draw3D warnings or errors after the second load. The staged LSP check reported 0 errors/warnings.

```text
19100:[    ScriptEngine] [ TRAC] [01:54:33.949] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
19238:[   ScriptRuntime] [  LOG] [01:54:37.899] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 134 passed, 0 failed
19292:[    ScriptEngine] [ TRAC] [01:54:46.614] [tm-control-mcp]  Loaded plugin 'tm-mcp-pack-3d' (version 0.1.0)
19430:[   ScriptRuntime] [  LOG] [01:54:50.605] [tm-mcp-pack-3d]  SELFCHECK SUITE: tm-mcp-pack-3d, 134 passed, 0 failed
```

## 2026-11-20 — Task 8 fix round 1

- Baseline `3b07274` (`-D DEV` LSP): 0 errors/warnings. Lease 5 / port 30500 is shared with Task 11a; staging only after the controller grants the handshake.
- R48: hiding a scene with `visible:false` removes its callouts immediately. This is not a close ghost; no hide transition was added.
- Live RED: fresh load at 02:00:42.352, then `SELFCHECK SUITE: tm-mcp-pack-3d, 134 passed, 5 failed` at 02:00:46.485 (`/tmp/draw3d-task8-f1-red.log`). The five failures reproduced a zero-chord hairpin dropping its mark, the 3 px terminal span ending the trim early, the 40 km near crossing projecting at `w=0`, the oversized box escaping the inset, and a null entry leaving one valid submission and one unpaired Save.
- Fixes: chevrons use accumulated projected sub-spans; arrows trim both core endpoints in projected arc length while retaining world dash coordinates; near clipping interpolates in double before final world-coordinate rounding; oversize text shrinks to no less than 60%, with safe-area clipping when necessary. Malformed entries are skipped in both passes, and callout batch state is restored on draw exceptions. The inset test permits 0.001 px boundary rounding; a preliminary run was 138/139 due to the original exact lower-bound comparison.
- Steady-state allocation estimate: callouts go from a new key string per entry plus one `GetKeys()` array per pass to neither (cached on the actual object handle, with scene/revision and font/layout invalidation). Text was already wrapped at normalization; text bounds are now measured only on cache misses. Vector uses a high-water sort-item pool and five shared box/face scratch arrays, replacing one sort item allocation per admitted mark and three box arrays plus face input/output arrays per filled box. This is a source count, not a CPU profile; Task 14 owns the load gate.
- Final live GREEN: fresh loads at 02:04:27.364 and 02:04:37.136; `SELFCHECK SUITE: tm-mcp-pack-3d, 139 passed, 0 failed` at 02:04:31.303 and 02:04:41.084. Both staged DEV checks and the source release check had 0 errors/warnings, with no game compile warnings. Staged digest: `b0629f1b563a0d3a9f07ff46953b1d4bc6ac2d785c49f83cefebcdcb2a52cbbe`. `pytest -q`: 58 passed. Handed lease back after both runs; no new window capture in this round.

## 2026-11-20 — Task 8 fix round 2

- Baseline `c662b18`: DEV LSP clean. Live RED after the instance-5 handshake: load at 02:14:07.551, then `SELFCHECK SUITE: tm-mcp-pack-3d, 139 passed, 4 failed` at 02:14:11.642 (`/tmp/draw3d-task8-f2-red.log`). The four failures were the 90° arrow's misaligned base (x 1000 vs 994.6), lost near crossing at 20 km, missing Restore after an injected setup fault, and a color-only edit resetting a fully shown label's weight to 0.
- Same-scene/same-ID callout replacements carry the interned animation handle through the validated store commit; the text measurement cache stays on the immutable revision. There is no global collection or frame-time key lookup. The stable handle is shared only by live object revisions and any retained snapshot/close ghost. The lifecycle regression checks 100 create/patch/close cycles plus removal, TTL expiry and epoch clearing against the DEV animation instance count.
- Arrow bases use the actual projected trim point, and their axis is the base-to-tip chord. NanoVG Save and setup are separate; the batch is marked open before setup, so an exception restores it exactly once. Segment, polygon and dash intersections remain in camera-relative homogeneous `(x, y, w)` through projection; they never round back to the camera's large world coordinates.
- First live GREEN pair: 143/143 at 02:17:27.344 and 02:17:37.651, with clean staged LSP and game compile. Lease returned while Task 11a used it.
- Final delta: the 144th test (`Callout_AnimationReleasedWithObject`) and its DEV-only lifetime counter were checked by DEV/release LSP (0 errors/warnings); host `pytest -q` passed 58/58. Those checks do not execute the ownership regression: live run pending; game unavailable after the 02:18 crash. No further lease operations were attempted.

## 2026-11-20 — Task 8 fix round 3

- If the projected trim-to-tip chord is degenerate (at most 0.01 px or non-finite), skip both the arrowhead and its trim; leave the core at its original endpoint. Other arrowheads still use their projected trim points.
- Added `Arrow_ReversalSkipsBothHeadAndTrim` for a 5 px stroke tracing x = 0 → 40 → 33.5, and the reversed route for the start cap. All 145 tests are registered exactly once. DEV and release `openplanet-lsp check`: 0 errors/warnings. Host `pytest -q`: 58 passed. New regression live run pending; game unavailable, so no in-game RED/GREEN or capture this round.

## 2026-11-20 — Task 9: MCP pack, tools, Status and Demo

Game unavailable (addendum): lease instance 5 crashed at 02:18. Evidence for this task is static checks plus DEV unit tests that are registered but not yet run in game; every live item is listed below as **live run pending**.

- Baseline `fa89bbe`: `openplanet-lsp check --plugins-dir ~/OpenplanetNext/Plugins --plugins-dir ~/src/openplanet/my-plugins` on source, `-D DEV`: `0 errors/warnings (6 info hidden: 3 unused field, 2 unused enum value, 1 unused function)`; release: `0 errors/warnings (31 info hidden: 26 unused function, 3 unused field, 2 unused enum value)`.
- Bridge readiness probe (the only bridge call allowed): `call.py GetReadiness --port 30500 --timeout 5` gave `Could not reach TM Control MCP at 127.0.0.1:30500: timed out`, `trackmaniaPids: []`. The live suites must therefore skip.
- Checkpoint 1 (AngelScript): `src/Api.as` (`Api::Call`/`Guarded`, `Status`, `SamplePath`), `src/Schemas.as` (names, descriptions, loose published schemas, `$defs`, annotations, output schemas), `src/Pack.as` (registration state machine behind a `PackBridge` seam), `src/Inspect.as` (Inspect and Project), `src/Demo.as`, `src/RendererState.as` (replaces the stub), `src/StatusUI.as`, with `Main.as` lifecycle wiring. DEV tests: `RendererState_Test.as` (3) and `Api_Test.as` (12), all registered (registry multiset check: 160 tests). LSP after edits, source `-D DEV`: `0 errors/warnings (4 info hidden)`; release: `0 errors/warnings (19 info hidden)`. The 15 new tests have not executed: **live run pending**.
- Checkpoint 2 (Python): `tests/live/conftest.py` (one `GetReadiness` probe, 5 s, on `TM_MCP_PORT` default 30500; skip on failure), `tests/live/test_tools.py` (the six brief tests; `test_namespace_isolation_mcp_vs_fixture` is `xfail(run=False)` until Task 13), `tests/live/test_validation.py` (bridge path through `call.py`, with a direct socket send above 100 kB because Linux caps one argument at 128 KiB; adapter path through `tm-control-mcp serve` over stdio; revision-unchanged check per case). `tests/validation/`: 53 cases from `make_cases.py` (9 adapter, 44 pack), covering every spec 04 code reachable from input; `unreachable.txt` lists the other four (`limit_scenes` needs 64 scenes first; `owner_unavailable` export-only; `renderer_unavailable` and `internal` are game states, covered by DEV tests). `tests/test_static_pack.py` (8 host tests): the tool list equals spec 05's table; descriptions ≤ 400 chars (max 373) with both facts verbatim in CreateScene and Status; published schemas are Draft 2020-12, closed, container types only; annotations and output schemas; spec 05's Status example validates against the Status output schema; the corpus shape and code coverage; every adapter case fails and every pack case passes the published schema under `jsonschema` Draft 2020-12.
- Mutation check of `test_static_pack.py` (temporary copy): an over-long description, a pack case the adapter would reject, a missing `duplicate_id` case, a tightened schema (`maxItems`) and `readOnlyHint` on Status each failed the suite; restored copy 8/8.
- Results: `pytest tests/live -q -rs` → `78 skipped, 1 xfailed in 5.41s` (every skip: `game not available (GetReadiness on 127.0.0.1:30500: ... timed out)`). `pytest tools -q` → `58 passed`. `pytest tests/test_static_pack.py -q` → `8 passed`. `pytest -q` (repo root) → `66 passed, 78 skipped, 1 xfailed`.
- Harness check without the game (`/tmp/t9harness`, not committed): a local fake socket with the real catalog from `Schemas.as` and the bridge's top-level checks, plus the real adapter binary `mcp-cli/target/debug/tm-control-mcp` (built 2026-11-15) on that private port. The adapter compiled the Draw3D catalog and listed 11 `Draw3D.*` tools; 53/53 corpus cases behaved as expected (9 `invalid_input`, 44 passed through to the pack); the bridge path rejected exactly the 9 adapter cases and passed the 44 pack cases. This proves the harness and the schemas, not the pack's codes: **live run pending**.
- Self-review against a host oracle (`/tmp/t9sim/oracle*.py`, not committed: a line-for-line Python port of `DemoFitScale`, `RotateYaw`, `CameraYaw` and the test's extent metric) found and fixed:
  - **Demo could draw mirrored.** A yaw cannot change handedness, and the world's handedness relative to `CamSnap.right` is not pinned by any existing test. `DemoFrame` now carries `flipX`, from the sign of `RotateYaw(+x)·cam.right`, so template +x is always screen right. Under either handedness the oracle shows no mirroring, geometry within 0.6999 of each axis and the bounds' tighter axis at exactly 0.6999, for all four templates at yaw 0, 90 and -135.
  - **The DEV test's extent check was wrong**, not the fit: padding depth by the radius over-reported 78% for region. `DemoExtent` now samples real geometry (box corners from `BoxRotation`, ring circles at full pulse, sphere bounding cubes in template axes), and the fill assertion checks the fitted bounds' corners at 70% ± 0.2%.
  - Tests that depended on the absolute camera axis (`CameraYaw(DemoCam(0)) == 0`, fixed world positions in front of or behind the camera) now place things with `cam.dir` and `cam.right`. Demo bounds no longer read uninitialised extents when a follower comes first.
  - Corpus paths traced by hand against `Scenes.as`, `Objects.as`, `ObjectKinds.as`, `Validate.as`, `Api.as`, `Inspect.as` and `Demo.as` for all 44 pack cases; no mismatch found. That is a reading, not a run: **live run pending**.
- After the fixes: source DEV LSP `0 errors/warnings (4 info hidden)`, release `0 errors/warnings (19 info hidden)`; `pytest -q` → `66 passed, 78 skipped, 1 xfailed`.
- Hardening from a read-through: `UnregisterToolPack` on unload and the once-per-second reconciliation are each wrapped in `try`/`catch`, so a failing bridge call cannot throw from `OnDisabled` or every `Update` (spec 07: each step guarded). Source LSP DEV and release still 0 errors/warnings; `pytest -q` unchanged.
- **Live run pending** (the game was unavailable for the whole task; nothing here has executed in Trackmania):
  1. Game-side compile of the new files (the LSP has missed real errors before; see the addendum).
  2. The 15 new DEV tests: `Renderer_ReasonsFollowSetting`, `Renderer_RebindQueuesAndCoalesces`, `Renderer_StatusJsonIsDetached`, `Schemas_DescriptionsAndFacts`, `Api_InternalAndSizeCheck`, `Api_StatusShape`, `Demo_PlacementScaleAndYaw`, `Demo_YawMatchesBoxRotation`, `Demo_MetricsScaleAndClamp`, `Demo_ReplaceOnlyOwnAndNoCamera`, `Inspect_SuggestedViewFitsBothAxes`, `Inspect_StatesAndCallouts`, `Project_ScreenAndBehind`, `SamplePath_FormsAndSelectors`, `Pack_RegistrationFlow` (`tools/run-plugin-tests.sh`, expecting 160/160). Task 8's `Arrow_ReversalSkipsBothHeadAndTrim` and `Callout_AnimationReleasedWithObject` are also still pending.
  3. `pytest tests/live -q` against a leased instance (`TM_MCP_PORT`): `test_tools.py` (5 tests + 12 Demo parametrisations; namespace isolation stays xfail until Task 13) and `test_validation.py` (53 bridge cases + 9 adapter cases).
  4. Registration in game: `RegisterToolPackEx` with metadata, the `pack_already_registered` replace on a hot reload, reconciliation after a tm-control-mcp reload, and the Status window from the Plugins menu.
  5. Step 4's window capture of the canonical example in the editor (box, route with arrowhead, moving ball, attached callout, vector renderer). Not taken.

## 2026-11-20 — Task 9 fix round 1

Review of `fa89bbe..4781f13`: Spec FAIL (Demo mirror), 1 Important and 9 Minor. Base `0281d2b` (spec 05 now requires explicit `destructiveHint: false`). The game is still unavailable, so the evidence is static; nothing below has executed in Trackmania.

- **I1, Demo mirror.** `CamSnap.right` is the direction in which clip x grows, which is SCREEN LEFT under the w < 0 convention (proved live by `Arrow_TrimCrossesShortSpans` and the Task 11a light fix). Round 0's `flipX` therefore added the mirror it was meant to prevent. It is removed, and placement is a pure yaw again (`DemoFrame.Dir = RotateYaw`). A host port of `FillCam`/`ProjectCam` (`/tmp/t9sim/cam_oracle.py`, not committed; it reproduces the live arrow-trim pixels 970.4/989.6) shows that under a pure yaw, world +x lands at the smaller pixel x at every yaw and pitch tried, and under both `mat4::Rotate` sign conventions. The brief's "+x lands at the larger pixel x" fails under the real convention, so as instructed the x coordinates **in the local-metre templates** are negated, not the transform. Only `route` changes (now `[90,0,-30] … [-90,0,-24]`); `region` and `callout` are symmetric in x, and `tour` stays verbatim in world coordinates. `CamSnap.right` carries the requested doc comment. The new DEV test `Demo_TemplateXIsScreenRight` checks through `ProjectCam` pixels at yaws {0, 90, -135, 37, 180} × pitches {0, -30, -70} that world +x is screen left and the route's first point is left of its last. It also checks end to end that the route `Demo` creates has u(first) < u(last). The `right`-based assertion in `Demo_YawMatchesBoxRotation` is gone, and `DemoCam` is now roll-free (pitch, then yaw).
- **M1.** `Start()` starts the publish coroutine before `StartPack()`. `StartPack()` catches any throw, logs it, and marks the registration failed (`lastError: "exception"`) so the once-per-second reconciliation retries.
- **M2.** `Reconcile` reads `ListToolPacks` first. When `Draw3D` is owned by another plugin, it records the collision (Status warning and window) and returns without calling `Register`, then checks again next tick. `Pack_RegistrationFlow` now asserts that two reconciles under a foreign owner send no registration.
- **M3.** `Api::Guarded` serialises the input once (`RequestBytes`) and passes the measured size to `RequestTooLarge(uint)`. While the handler runs, `g_sizeChecked` marks that input as measured, so the store handlers' `RequestFits` does not serialise it again. Direct store calls (tests, Task 13 internals) still check for themselves. The checked input is restored on every exit, including the catch and nested calls. `Api_InternalAndSizeCheck` asserts exactly one measurement per `Api::Call` and a cleared marker afterwards.
- **M4.** The Demo template-evaluation `internal` error is `retryable: true`. A grep found no other `"internal"` `Err` call (`Api::Internal` already sets it).
- **M5.** `OpenplanetCore.json` exposes only `getExceptionInfo()` (the message) and `PrintActiveContextStack(bool)`; there is no throw-site stack API. In a catch the stack has unwound, so the printed stack is the path to `Guarded`, not the throw site. `Api::Internal` logs the message and that stack, and a comment documents the limitation.
- **M6.** `schema`, `expectRevision` and `count` are published as JSON `number`. The pack rejects fractions with `bad_value` and a path. `count` and `expectRevision` already did; `Begin` now gives `bad_value` at `schema` for a fraction (or a non-number), and keeps `bad_request` for another whole version. There is a new DEV test, `IntegerFields_RejectFractions`, and three new corpus cases: `create-schema-fraction`, `apply-revision-fraction` and `samplepath-count-fraction`.
- **M7.** Every corpus case stores its exact hint in `expect.pack.hint`, and `test_validation.py` asserts equality (spec 08 A9). There is a new `create-limit-scenes` case with a `setupFill` field: the runner creates scenes until the caller owns 64 (counting existing mcp scenes), sends the 65th, and closes what it created. `limit_scenes` is removed from `unreachable.txt`. The corpus has 57 cases (9 adapter, 48 pack). Range hints are V.Num's `"Use a finite number between " + lo + " and " + hi + " (inclusive)."`. They are written assuming the game formats floats like `%g` (`0.02`, `0.1`, `86400`), as the live RED log showed (`expected 994.6, got 1000`). The new host test `test_hints_appear_in_the_source` requires each hint to be a literal in `src/*.as` or one of seven listed concatenations.
- **M8.** The status window reads `g_renderer`, `g_pack`, the once-per-second cache (`g_statusExe`, `g_statusEpp`), `g_epoch` and `g_store` directly, counting owners without JSON. It no longer calls `StatusOutput()` each frame.
- **M9.** `Status`, `CreateScene`, `ApplyScene`, `SetPlayback` and `Demo` carry `"destructiveHint": false`. `test_metadata` requires it explicitly, and `true` on `CloseScene`.
- Results: source LSP `-D DEV` `0 errors/warnings (3 info hidden)`, release `0 errors/warnings (19 info hidden)`. `pytest -q` (repo root): `67 passed, 82 skipped, 1 xfailed` (every live skip is `game not available`). `pytest tests/test_static_pack.py -q`: `9 passed`. `make_cases.py`: `wrote 57 cases`. DEV registry: 162 `Reg` calls (new: `Demo_TemplateXIsScreenRight`, `IntegerFields_RejectFractions`).
- Mutation check (temporary copy): dropping Demo's `destructiveHint`, reverting `schema` to `integer`, changing the `limit_scenes` hint in `Scenes.as`, and deleting the `limit_scenes` case each failed the static suite; the restored copy passed 9/9.
- No-game harness (`/tmp/t9harness`, not committed: a fake socket with the real `Schemas.as` catalog and the bridge's top-level checks, plus the real adapter binary): the adapter lists 11 `Draw3D.*` tools; 57/57 cases behave as expected on the adapter path; the bridge path rejects exactly the 9 adapter cases and passes the 48 pack cases. This proves the schemas and harness, not the pack's codes or hints.
- **Live run pending**, in addition to the Task 9 list above:
  1. I1 handedness probe: `Demo {name:"route"}`, then `Project` on the returned input's first and last points must give u(first) < u(last). Also look at the capture: the arrowhead must be on screen right.
  2. `Visual.LookAt` with Inspect's `suggestedView`: the FOV the game applies, and `Inspect` after `LookAt` reports the scene `onscreen`.
  3. Game-side compile of `Json::Value@ handle = @input` in `PackDispatch` (the `&in` handle conversion).
  4. Pack id collision (another plugin registers `Draw3D` first: Status warning, no registration attempts) and `pack_busy` (wait for the next tick).
  5. The time of a frame that rejects a 16 MiB request (one serialisation in `Api::Guarded`).
  6. A `StartPack` throw fixture: the plugin keeps running, `lastError` is `exception`, and reconciliation registers within about a second.
  7. The new DEV tests `Demo_TemplateXIsScreenRight` and `IntegerFields_RejectFractions`, plus the changed `Api_InternalAndSizeCheck` and `Pack_RegistrationFlow`, and every Demo test, since the roll-free `DemoCam` changed (expect 162/162).
  8. `test_validation.py`'s exact hints, especially the `%g` range hints and `create-limit-scenes` with other mcp scenes present.

## 2026-11-20 — Task 11a fix round 1

Review of `6077080`: Spec FAIL / Needs fixes (memory safety confirmed clean). The game is unavailable (R54), so the evidence for this round is `openplanet-lsp check` (DEV and release) and the native packet unit test under Wine. No staging, no bridge calls.

- Merged `draw3d` (`b266834`: T7 round 3, T8 rounds 1–3, T9 WIP) into `t11a` as `561ab1a`. Conflicts in `src/TestKit.as` (`Reg` lines) and this file were resolved by keeping both sides; 172 `Reg` lines, no duplicates. Merged tree LSP: DEV `0 errors/warnings (3 info hidden)`, release `0 errors/warnings (19 info hidden)`.
- Static evidence only: DEV and release `openplanet-lsp check --plugins-dir ~/OpenplanetNext/Plugins --plugins-dir ~/src/openplanet/my-plugins` on the worktree source, plus the native packet test under Wine. Nothing ran in game this round; every new or changed test below is **live run pending**.

Important items:

1. **Range count from emission.** `TessRange.count` is now `trans.Length - first` after the object is emitted (never the pre-count), and a range is added only if the object emitted translucent vertices. `PacketWriter.Write` now builds and calls `Encode`, which returns 0 before allocating or writing anything unless every range has `first ≤ nt`, `count ≤ nt − first`, `count % 3 == 0`, and Σ count == nt. Test: `Packet_RangeMismatchWritesNothing` corrupts the last build's ranges five ways (count past the end, start at the end, not a multiple of 3, a missing range, a repeated range); each `Encode` must return 0 and leave a zeroed header byte untouched.
2. **No leaks on throw.** Every probe-using test now wraps its body: `try { … } catch { p.Fail(getExceptionInfo()); } p.writer.Release();`. `PacketProbe::Fail` releases and then rethrows. `Sphere_TranslucentBakesLighting` releases both probes on both paths. No catch is empty.
3. **Light (R34).** The light was mirrored. `cam.right` is the direction in which clip x grows; with the Camera convention (w < 0 in front) that is screen LEFT. So −screenRight is +`cam.right`, and the light is now `TessLight(cam) = normalize(cam.right + cam.up − cam.dir)`. New test `Light_UpperLeftThroughWireMatrix`, on the identity camera and the asymmetric `FixedCam`: (a) re-derives the DLL's light from the 16 wire floats exactly as `pass.cpp` `camera_frame` does (inverse of the x / flipped-y / w rows) and requires agreement within 1e-4; (b) projects `pos + 10·forward` and that point plus `0.5·light` through `RefNativeProject` (wire matrix, D3D pixel space) and requires x and y to both decrease by more than 1 px (up and left). `Sphere_TranslucentBakesLighting` now takes its expected light from that wire-matrix derivation, not the producer formula.
4. **Ring normal.** `RingAxis` scales by the largest component, then normalizes. A non-finite or zero axis skips the ring and increments `Tessellator.degenerate`, with no NaN emitted; the count rule uses the same check, so pre-count equals emission. Test `Ring_NormalNormalized`: `[0,2,0]` and `[0,0.5,0]` both give 48 segments with every endpoint at radius 2 ± 1e-3 in the y = 0 plane. A test-forced `1e-30` normal still draws a circle (not degenerate). A forced zero normal emits nothing and counts 1 degenerate. Validation still rejects a zero normal at the API.
5. **Chevron skip.** The vector renderer's projected-length rule moved to the free function `PathChevronFits(cam, geom, from, to, width)` in `Vector.as`. `VectorRoute::ChevronIntervalFits` delegates to it, so the vector rule is unchanged and `Chevron_HairpinKeepsMark` still covers it. The native producer's `Chevron` calls it in place of the chord test, so both renderers skip identically. Test `Chevron_HairpinIntervalKeepsMark`: a 5.9 m "on" interval that doubles back has a chord under 16 px and about 230 px of projected length; the shared rule keeps it, and the packet has exactly one 2-arm overlay mark. The hairpin is also a pre-count fixture.

Minor items:

6. `budgetSkipped` counts only `Drawable` objects from the cut onward. `Budget_WholeObjectsOnly` adds a callout and a behind-camera box after the cut and still expects 2.
7. Per-frame allocations. Count/route scratch (`TessCount`, `TessRoute`) is reused by `Build`; `Count` (the test seam) still allocates. The box corner array is a member. The tube-frame cache moved from a `SeqKey(sceneSeq) + ":" + id` dictionary with a per-frame `GetKeys()` sweep onto the immutable `PathObj` revision (`PathObj.tessCache`, checked against `geom` identity), so there is no key string, lookup or sweep. Edits replace the object, so stale frames go with the old revision.
8. R55. A sphere whose camera distance is at most its drawn radius returns `kRangeCullFront`. An opaque enclosing sphere has its triangles reversed (the solid pipeline only culls back faces), as an inside box already was. The silhouette outline is skipped from inside, as before. Test `Sphere_InsideCullsFront` checks that the opaque shell faces inward (all triangles), the translucent shell keeps outward winding with flags = 2 and no outline, and an outside translucent sphere gets flags = 0 and a 48-segment outline. Two inside-sphere pre-count fixtures were added.
9. **LSP misses: two game-compiler warnings** from the 02:18:07 compile (`Openplanet.log` in the crash evidence folder), neither reported by `openplanet-lsp check`:
   - `Tessellate.as (617, 46) : WARN : Signed/Unsigned mismatch`, `interior * (12 * kTubeSides) > limit`: a double compared with a non-constant `uint`. Fixed with `double(limit)`.
   - `Tessellate_Test.as (36, 43) : WARN : Signed/Unsigned mismatch`, `(n.trans == 0 ? 0 : 1) != p.counts[2]`: an int ternary compared with a `uint`. Fixed with `uint(…)`.
   The rule (AngelScript `CompileComparisonOperator`): a comparison warns when a non-constant operand's signedness differs from the common type. That includes `uint` against a float or double, because the common type is then signed. I audited every comparison added this round by hand against this rule. The LSP-repo todo (`/home/xertrov/src/lsp-openplanet/todo-cover-cases-next.txt`, per CLAUDE.md) does not exist on this host, so the cases are recorded here; the controller can forward them.
10. The second-GREEN paragraph in the Task 11a section above now records the crash instead of a "bridge timeout".

Golden. No offline AngelScript runner exists, so the golden cannot be re-emitted this round. By construction it should not change. Decoding the committed bytes shows the only translucent geometry is one uniformly coloured, unlit box (`rgba 0x29291802`, one range `(0, 36, flags 0)`): no lit translucent vertex, no ring, no dash style, no chevron overlay. The sphere is opaque and the camera is outside it. The only changed inputs are the light (translucent lit vertices only), rings, chevrons, an inside-sphere, and range bookkeeping. The ranges come out equal: one box, `trans.Length − first = 36`. So the old golden and sha stay in place, and `Packet_GoldenBytes` re-checks them on the next live run (**golden re-confirmation pending live**). The native decode of the committed golden, using the native-lane `draw3d_packet.exe`, `dist/current.dll` and fakes (byte-identical to `../tm-mcp-pack-3d-native/native/build` at 312a1bb), copied into this worktree's private Wine scratch prefix and run with the same `C:\…` arguments as before, gives:

```text
golden C:\canonical.packet: 22160 bytes, seq 42, solid 672, translucent 36 in 1 ranges, strokes 166, dashes 0
decode_golden_if_present PASS
PASSED: 1016 checks, 0 failed
```

Registry: 177 `Reg` lines, each matching exactly one `[Test]` function, no duplicates (5 new: `Packet_RangeMismatchWritesNothing`, `Light_UpperLeftThroughWireMatrix`, `Ring_NormalNormalized`, `Chevron_HairpinIntervalKeepsMark`, `Sphere_InsideCullsFront`).

Final static results (worktree source): `-D DEV` `0 errors/warnings (4 info hidden: 3 unused function, 1 unused field)`; release `0 errors/warnings (20 info hidden: 18 unused function, 1 unused enum value, 1 unused field)`. Native worktree not modified; nothing staged; no bridge calls.

Live run pending (next available game, with the T8 144th-test and reversal runs): RED/GREEN of all 177 registered tests, especially the 5 new ones and the rewritten `Sphere_TranslucentBakesLighting`, `Budget_WholeObjectsOnly`, and `TessCount_MatchesEncodedObjects`; `Packet_GoldenBytes` re-confirming sha `4821e40a…`; a clean game compile with no Signed/Unsigned warnings; and a visual check that a lit translucent sphere is brightest on its upper left, matching the opaque one.

Status: DONE_WITH_CONCERNS (static only; game unavailable).

## 2026-11-20 — Task 13: native binding, exports, builders, fixture consumer

Base `385bbd0` (T1–T9 + T11a + native lane). Commits: `bcefdf0` (native fix batch), `90f63a9` (AS fix batch),
`18da3b9` (Task 13 proper), plus this checkpoint.

### Build profile evidence

`BuildProfiles.as` has one verified profile, `2026-02-02_17_51`, with `viewport + 0x6E0 → +0xF0` device,
`+0xF8` immediate context, `+0x110` swapchain. Evidence:
- offsets and technique: `../tm-epp-lines/src/Helpers.as:21-26` (`SampleDx`: `Dev::GetOffsetUint64(vp, 0x6E0)`,
  then `+ 0xF0`, `+ 0xF8`, `+ 0x110`);
- the running build's `ExeVersion` string: `XppSession/src/NativeBuilds.as:65`
  (`app.SystemPlatform.ExeVersion == "2026-02-02_17_51"`) and
  `research/2026-09-10-Custom3DSkins-EvidenceIndex.md:13` (BuildInfo `date=2026-02-02_17_51 git=128149-c7d05ad2551
  GameVersion=3.3.0`, Openplanet 1.29.14, the build every pool instance runs).
The first hop reads a field of the live `CDx11Viewport` nod (`Dev::GetOffsetUint64`, as in the reference); every
hop through a raw pointer after it is `Dev::SafeReadUInt64` and must be non-null and 8-byte aligned. An unknown
build makes no read (`UnknownBuild_NoRead` counts the sampler calls). Gate table: no gate has passed, so a
release build stays `vector` with `gate_failed:G0`; DEV is eligible so G0–G3 can be run.

### Fix batch disposition

| Item | Disposition |
|---|---|
| AS 1 zero radius/diameter → `degenerate_geometry` | implemented by me (`90f63a9`, `ZeroSize_IsDegenerate`) |
| AS 2 TTL sweep in `Expire()`, called by `SetNow` | implemented by me (`90f63a9`, `Ttl_SetNowExpires_CopyKeepsClock`) |
| AS 3 `Scene.Copy` assigns the clock | implemented by me (`90f63a9`, same test) |
| AS 4 1 MiB boundary at 1048576 / 1048577 | implemented by me (`90f63a9`, `RequestLimit_ExactBoundary`) |
| AS 5 anchor-chain comment | implemented by me (`90f63a9`, `Scenes.as` `CheckReferences`) |
| AS 6 / R36 `bad_format` from `D3Stats.backbufferFormat` | implemented by me (`18da3b9`, `Native_BadFormatSwitchesToVector`, `Native_FormatTableAndDllName`) |
| AS 7a vector dash sign | implemented by me (`90f63a9`, `DashPhase_VectorMatchesProducer`) |
| Native 7 non-zero inter-section padding → `D3_ERR_PACKET` | implemented by me (`bcefdf0`, `section_padding_must_be_zero`; RED with the check removed: 10 failures) |
| Native 8 golden digest without packet FAILs | implemented by me (`bcefdf0`; verified FAIL with a lone `.sha256`, SKIP with neither) |
| Native 9 zero-length ranges; reserved capFlags/flags bits; RESOURCE path; device loss resets pending | implemented by me (`bcefdf0`: `zero_length_translucent_ranges`, `reserved_bits_each_rejected`, `copy_growth_failure_is_resource` via host-only `DRAW3D_PACKET_SEAMS`, device-loss assertion in `bind_detach_and_device_loss_reset_sequence`) |
| Native 10 `real_device` SKIP not green | already fixed (`dc95c39`: exit 77 and `SKIPPED (real-device bind not exercised)` in `just native-lifecheck`) |
| Native 11 stale entry in an actually freed region | implemented by me (`bcefdf0`, `releaseall_skips_freed_regions`: a VirtualFree'd executable page and an unloaded DLL image) |
| Native 12 compile-fault loop: context/swapchain refs and fresh image | implemented by me (`bcefdf0`; `cf000c9` had only idle + device refs) |

### Static verification

- LSP (source snapshot `info.toml + src/`, typedb `~/tm-instances/main/openplanet`): DEV and release
  `0 errors/warnings` after every batch; fixture consumer (with the pack's exports compiled in) DEV and release
  `0 diagnostics`. Note: `~/OpenplanetNext` was replaced by a symlink stub at 11:55, and running `openplanet-lsp
  check .` on the repo root now walks `native/build/wine-prefix/dosdevices/z:` → `/` and never finishes; check
  the staged tree (as build.sh does) or a snapshot without `native/`.
- Host `python3 -m pytest -q`: `72 passed, 138 skipped` (was 67/82/1 xfailed: the T9 xfail placeholder is now the
  real parity tests; new host `test_parity_corpus.py` 4 tests).
- Native under the project's Wine isolation: unit 35/0, packet 1128/0 (golden 22160 bytes decodes), lifecheck
  517/0, real device 16/0, render 493/0 (24 scenarios), loadcheck 35/0, export oracle 11 names, imports
  KERNEL32 + msvcrt. Artifact `draw3d_0100_be551342.dll`.
- DEV registry: 194 `[Test]` functions, all registered exactly once (179 + 15).
- Spec correction: spec 06 `OpPatch(id, Json::Value@ set)` cannot compile (`set` is an AngelScript keyword); the
  parameter is `fields`.

### build.sh native step

`./build.sh dev` failed at its native step (`ctest --no-tests=error`: "No tests were found"; CMake defines no
ctest tests, the gates live in `native/justfile`). It now runs `just --justfile native/justfile native-all`
(build into `native/dist` with `current.txt`, then unit, lifecheck, loadcheck, oracle and render under the
isolated Wine), keeping the input-hash cache. The earlier cmake call had reconfigured `native/build` with
`CMAKE_BUILD_TYPE=Release`, so the staged artifact is `draw3d_0100_0eb1091a.dll` (same sources as
`be551342`, different build type in the cache); all gates passed on it inside build.sh: unit 35/0, packet
1128/0, lifecheck 517/0, real device 16/0, loadcheck 35/0, oracle 11, render 493/0.

### Live (lease l5-1795136321, instance 5, port 30500)

- Staging: `OPENPLANET_DIR=…/compatdata-5/…/OpenplanetNext TM_MCP_PORT=30500 ./build.sh dev`. Staging diff clean;
  staged-tree LSP `0 errors/warnings`; DLL and `bin/current.txt` staged.
- Game compile at 12:46:38: no compile error or warning for the pack. `Draw3D: loaded …/bin/draw3d_0100_0eb1091a.dll
  (ABI 0x00010000)` and `Draw3D: released any leftover Draw3D binding` (start-up `D3_ReleaseAll`).
- DEV suite: `SELFCHECK BEGIN … 194 registered`; 141 PASS, 0 FAIL, then **the game crashed** in the 142nd test,
  `TessCount_MatchesEncodedObjects` (T11a), right after `Packet_GoldenBytes` PASS (golden sha
  `4821e40a…` re-confirmed live). New tests that passed live: `ZeroSize_IsDegenerate`,
  `Ttl_SetNowExpires_CopyKeepsClock`, `RequestLimit_ExactBoundary`, `EmptyPacket_HeaderOnly`.
- **INCIDENT 12:46:42:** `Crash in "Openplanet.dll"` dialog (window `0x7800006`), game pid 527645 alive, frozen
  (main thread in a futex wait), bridge unreachable. `LogCrash_EA18000000124300.txt`: access violation writing
  `0x7FDA0000` with `rdx = 0x4B503344` ("D3PK"), `rcx = 0x7FDA0000` — the same signature as the 02:18 T11a
  incident: a PacketWriter writing its header into an invalid `Dev::Allocate` block. **The staged build has no
  destructor** (`grep ~PacketWriter` on the staged tree: none; frees only in `PacketWriter.Release()` and
  `NativeRenderer.Release()`), so the GC-destructor explanation of the first incident does not cover this one;
  root cause (later, below) is the writer's grow step. The native renderer was not involved: the suite runs in `Main()` before the
  publish loop starts, so nothing was bound or submitted. Evidence:
  `.superpowers/sdd/2026-11-19-draw3d-pack/evidence/t13/` (`LogCrash_EA18000000124300.txt`, `Openplanet.log`,
  `hang-1250.png`, `crash-dialog.png` attempt). The dialog was not dismissed and the lease was not released (hard
  rule: never stop or restart a game); recycling it is the controller's decision.
- **Root cause (both incidents):** `PacketWriter.Reserve` grew by `Dev::Allocate(new)` then `Dev::Free(old)`, and
  the header write into the *new* block faulted. Evidence: (a) both crashes are in the same test,
  `TessCount_MatchesEncodedObjects`, the first test whose writer grows past its first block (every earlier packet
  test allocates exactly once); (b) both faulting addresses (`0x11A20000`, `0x7FDA0000`) are 64 KiB-aligned
  allocation bases written at offset 0 with "D3PK"; (c) the 02:18 build had a destructor and this one does not,
  so the destructor was not the cause; (d) Editor++ abandoned `Dev::Allocate` for the same reason in 2025
  (`MemoryAlloc.as`: "I think this started crashing the game"). **Fix:** each writer allocates one block of
  `kPacketMaxBytes` (8 MiB, the packet limit) on first use and frees it only in `Release()`, so it never grows.
  Spec 03 § Frame packet amended. LSP DEV + release 0/0.
- **Fix round 1 (team-lead R61 audit).** Audit of every size/count computation in `Packet.as`, `Tessellate.as` and
  the TessCount seam found **no negative byte math**: `PacketSection`/`PacketLength` widen to `uint64` before
  multiplying (`return (uint64(count) * stride + 15) & ~uint64(15);`); `Encode` rejects `size > kPacketMaxBytes`
  before reserving; `RangesCover` rejects `range.first > nt || range.count > nt - range.first || range.count % 3`
  and requires the sum to equal `nt` before any write; `Pad` subtracts in `uint64` from a value rounded *up*;
  `SpanCount` returns 0 for `hi <= lo` and `SpanAt` is monotonic, so `last - SpanAt(lo)` cannot wrap. The fault's
  `r12 = 0xFFFFFFF0` is the 32-bit form of the `~15` alignment mask, and a negative size would have faulted in
  `Dev::Allocate` or `Pad`, not at offset 0; the evidence fits the grow-and-free step (fixed in `ab2b26d`).
  Hardening anyway: `Reserve` returns true only when `buf != 0` and `kPacketHeader <= bytes <= cap`
  (cap = `kPacketMaxBytes`); a zero allocation warns and returns 0 (DEV seam `testFailAllocate`). New test
  `Packet_NegativeMismatchWritesNothing` (range count ±14/±16, first/count = 0xFFFFFFF2/0xFFFFFFF0, failed
  allocation): each returns 0 with the poisoned header untouched, then recovers. DEV registry 195/195.
  Static: LSP on exact staged bytes (scratch `OPENPLANET_DIR`, `build.sh release-check` + DEV manifest) 0/0
  release and DEV; staging diff clean; host pytest 72 passed / 138 skipped.
- **Fix round 2 (T13 review: Spec FAIL / Needs fixes).**
  - C1: `Meta::ExecutingPlugin()` inside an export is the caller, so `callerId == SelfId()` made every plugin scene
    operation `owner_unavailable`. The pack id is now cached once in `Main` (`CacheSelfId`, first line, own context);
    `ExportCall` reads `ExecutingPlugin()` only for the caller and `ExportCallAs` compares against `g_selfId`
    (never refilled from an export). Test `ExportCall_UsesCachedSelfId` swaps the cache and expects the result to flip.
  - I1: the gate-fail return finishes a running rebind with the gate reason; `Release` (via `Native::Detach`)
    finishes it `detached`. Test `Native_RunningRequestAlwaysFinishes` (also re-queues after the finish).
  - I2: `-DCMAKE_BUILD_TYPE=Release` pinned in the justfile; the state file records `<inputhash> <dll>`, and the cache
    skips only when `current.txt` names that DLL and its sha256 matches the name; `test/render/out` is no longer an
    input. The `be551342`/`0eb1091a`/`0bcc47e7` hash drift was the PE link timestamp (3 fields: COFF TimeDateStamp,
    CheckSum, export TimeDateStamp; same size, same code), so the DLL is now linked `--no-insert-timestamp`. Two
    clean rebuilds give **`draw3d_0100_42a170b8.dll`**; all native gates passed (unit 35, packet 1128, lifecheck 517,
    real device 16, loadcheck 35, render 493).
  - I3: parity `scrub` drops Status-only keys only for Status (`camera` stays volatile for Inspect's live view);
    `only_scene` and the lifecycle check use the entry key `scene`; ListScenes asserts each side lists exactly its
    case's scene.
  - M2: `DrawNow` ERR_STATE/ERR_ARGS go through `Detach("binding")`. M3: a `bad_format` reason adds a Status warning
    (rebind needed on the same swapchain); spec 02 says so. M1 parked (R62).
  - Static: LSP on the exact staged bytes 0/0 (DEV + release; src, DEV manifest and DLL byte-identical); host pytest
    72 passed / 138 skipped; DEV registry 197/197.
- **Fix round 3 (crash #4, lease boot 13:41).** The live boot proved the 8 MiB single-block fix
  (TessCount, Golden, Budget, Box tests passed), then `Sphere_TranslucentBakesLighting` logged
  `Unable to free memory at 0x2EE320000 … not allocated by this plugin` and the next test read 0xFFFF…FFFF.
  **Root cause of every Draw3D crash (#1–#4) is an Openplanet `Dev::Free` defect**, found by disassembling
  Openplanet.dll (`~/src/openplanet/research/tm2020/2026-11-20-OpenplanetDevFreeWrongTracker.md`):
  RemoveAllocation shifts the plugin's allocation list down over the found slot *before* deleting the tracker
  at that slot, so freeing any block other than the plugin's newest destroys the NEXT block (VirtualFree) and
  leaves a dangling tracker. Grow pair (Allocate new, Free old) → new block unmapped → header write faults at
  its base (#1–#3). Two probes freed oldest-first → second free "not allocated", dangling tracker → garbage
  read (#4). `Dev::Allocate` fails only as 0 (VirtualAlloc NULL, logged); the -1 was a dangling read, not a
  sentinel. **Fix:** `src/DevMem.as` owns every Dev::Allocate/Free: frees only pointers it handed out
  (0/foreign/double ignored and logged), and a real Dev::Free always targets the newest live block (older
  frees are deferred and released top-down). Tests (`DevMem_Test.as`) model the defective list:
  `DevMem_FreesOnlyNewestLive`, `DevMem_FailureAndForeignPointers`, `DevMem_TwoWritersReleasedOldestFirst`.
  DEV registry 200/200. LSP on exact staged bytes 0/0 (DEV + release); host pytest (`TM_MCP_PORT=1`)
  72 passed / 138 skipped.
- Pipeline note: the build on the 13:40 instance-5 boot came from my accidental 13:38:44 stage into the
  primary prefix (overlay lower layer), via `tools/run-plugin-tests.sh`'s default `OPENPLANET_DIR`.
- Incident: at 13:52 a repo-root `pytest -q` collected `tests/live` (default port 30500) and ran against lease
  l5-1795143044 (non-DEV build; instance alive afterwards). Host pytest now always runs with `TM_MCP_PORT=1`.
- **Live round (lease l5-1795143044, instance 5, port 30500), final.** DEV suite `200 passed, 0 failed`
  (14:17:28, HEAD b7cd859); `pytest tests/live` **139 passed, 1 skipped** (the deliberate callback-skipped
  unload "not tested"), 0 failed; Status `renderer.mode == native`, rebind `done`, image `bound`,
  backbufferFormat 91, framesDrawn rising; canonical window grab `docs/evidence/t13-canonical-native-final.png`
  (native translucent box + outlines with depth, route + arrowhead, NanoVG callout + leader). Engine
  `TakeScreenshot` does not include the Draw3D composite (`docs/evidence/t13-canonical-engine-shot.jpg`): the
  runbook capture is a window grab (also for T16 clips). Present-session note sent.
- **Fix round 4.**
  - Json null quirk: `JIsNull` (`Json::Write(v) == "null"`) in two tests; one similar `GetType()` check passes live,
    so construction-dependent. Demo scale: relative tolerance 1e-5.
  - Callout animation: decisive live probe. A bare `CalloutObj()` dropped immediately stays alive while a bare
    `CalloutAnim` (PODs) dies at once, and the count falls ~7 frames later: `CalloutObj` holds handles, so it
    is GC-tracked and AngelScript destroys it on a later incremental GC step. Clearing the scene's `objects` and
    `byId` before Close changed nothing. Not a leak; the destructor counter measured GC timing. The DEV counter
    is removed and the test checks reachability from the store after Close, remove, TTL expiry and map change.
  - R66 (owner): attribution follows the executing plugin. A consumer's tool-pack handler runs inside
    tm-control-mcp's dispatcher (live round 1: owner `plugin:tm-control-mcp`). The fixture queues the request and
    a worker started in its Main runs the export; `Result` polls. Live: worker executing `draw3d-consumer`,
    owner and G4 tests pass. Spec 06 § Attribution and dispatch nesting added.
  - Harness: parity `render` and animated Inspect fields volatile; the lifecycle test waits for the
    once-per-second images snapshot; suggested-view test enters the editor from the Menu; radius 0 corpus case
    `degenerate_geometry` (+ out-of-range case 101 for `bad_value`); runbook window grab (pipefail-safe lookup).
  - LSP misses (logged in evidence/t13-live/lsp-misses.md; the lsp todo file path is absent on this host):
    value declaration of a class without a default constructor; the Json null-type runtime quirk.
- Recovery: instance 5 was found cold and the lease gone (reclaimed), so there was no dialog left to close. The
  re-acquire was refused `primary-busy` (the user's main game is running; the pool refuses boots while it does).
- Done live later on 2026-11-20 (see the T13 final live round below: DEV 200/200, live pytest 139/0, native
  mode, window-grab canonical capture, Present note sent). Was pending live: the remaining 53 DEV tests (including the 11 new `Native_*`,
  `Stability_*`, `UnknownBuild_NoRead`, `ExportOwner_Rules`, `OwnerLoss_DropsOnlyThatOwner`,
  `DashPhase_VectorMatchesProducer`), `pytest tests/live -q` (test_parity.py, test_lifecycle.py, T9 suite),
  Status `mode: native`, the canonical-example capture (native marks + NanoVG callouts), and the Present-session
  note (send only after the exports have run in game).

## 2026-11-20 — Task 14: gates, acceptance, performance

Leases: l5-1795143044 (instance 5, port 30500) until the fleet-wide Steam exit at 17:32:51 (all instances
cold, Steam cm=NO; l5 log ends cleanly, no LogCrash; evidence `docs/evidence/raw/l5-down/`), then
l5-1795162411 (same instance/port, booted by team-lead after Steam returned). The second lease (for G6) was
cancelled before boot. After the outage every `tmc` call needs `TM_LEASE_SOCKET=/run/user/1000/tm-ci-lease.sock`.
Running report: `.superpowers/sdd/2026-11-19-draw3d-pack/task-14-report.md`.

- **Gates** (`docs/evidence/gates.md`): G0–G5 and G7 PASS; G6 NOT TESTED (final: needs a clean data folder,
  i.e. a second instance). G0's first live diagnostic read `presentNested: no` — a detector false negative
  (RtlCaptureStackBackTrace stops at Openplanet's script-call stub). The detector now scans the live stack with
  team-lead's guards (UNKNOWN when unscannable, YES only on the draw thread); probe evidence
  `docs/evidence/gates/G0/probe/`; rerun yes on DLL draw3d_0100_902d42f5 (1150/1150). This change is in the T14
  review scope.
- **Eligibility** (R74): `kGatesPassed = {G0, G1, G2, G3, G4}`; budgets are a separate quality bar (T14b).
  The user's main game is unaffected either way: non-dev mode has no `Dev::` and renders vector.
- **Performance:** all four spec 08 budgets missed (`docs/evidence/perf.md`) → T14b.
- **Acceptance** (`tests/live/test_acceptance.py`, `docs/evidence/A<n>/result.json`; dispositions match result.json):
  A1, A3–A6, A8–A11, A14 PASS; A2 PARTIAL (test-drive PASS, solo play not tested); A12 PASS (team-lead taste
  review); A13 a PASS, b PARTIAL (empty packet then nothing asserted; marks early in the 0.2 s fade not grabbable),
  c PARTIAL (idle only: no live stall seam); A7 SKIP (owner's lease configuration); A16 SKIP (covered by AS
  `UnknownBuild_NoRead`); A15 PASS 12/12 (extent 0.50–0.67); A17 PASS 6/6.
  Harness fixes (not product): A3 pure-magenta mask; A4 tint over the 3D view only; A15 extent from projected
  drawn geometry (Inspect screenBox is a bounding sphere), replay waits for marks gone/back and compares on the
  mark pixels; A17 evaluator mirrors the whole-lap end pose. The new lease runs on a nested KWin/Xwayland
  (DISPLAY=:105, 1920×1058): window lookup and capture use the game process's DISPLAY, and A17 reads the
  viewport from `Draw3D.Project`.
- **Spec 04** (R75): follow evaluator step 2 now states that a `loop` exactly on a completed lap shows the path
  end (0c7e45c), matching Clock.as.
- **Fix round 1** (T14 review: Spec FAIL narrow / Quality Needs fixes). `evidence.capture` rejects any grab
  byte-identical to an earlier one in the run (retry, then `StaleGrab`): the first A8 compared two identical grabs
  and A5 had repeated orbit frames. Reruns on DLL draw3d_0100_f58a7508 (DEV 201/0): A8 PASS (native vs vector differ
  0.39 %, vector covers 99.99 % of the native footprint), A5 PASS (fresh frames, 0 duplicates in 54 raws), A3 PASS
  (span of drawn geometry asserted, max 45 px; lone UI-edge pixels excluded by a clump rule), A13 (b) asserts lastPacketBytes 160, a
  packetsAccepted delta and nothing after the empty packet, A14 PASS with budgetSkipped 0 after the empty packet,
  A17 PASS with a live once-arrival bracket and a capture per case. Dispositions corrected (A2, A13). Minors: M1
  spec 03 drawThreadId is the recorded calling thread; M4 unbind clears presentNested/drawThreadId (lifecheck +10
  checks, 556); M5 budgetSkipped reset on the empty path; M6 A14 comment (56 = 66 − 10 culled); M8 G2 covers 12 %
  of the frame (gates.md); M9 x_env keeps the game's XAUTHORITY when it has one. Native ladder green (unit 35, packet
  1128, lifecheck 556, device 16, loadcheck 35, render 496).
- **T14b** (R76, after the STOP-AND-REPORT profile `docs/evidence/perf-profile/`):
  - **Measured AS per-op costs on DEV Openplanet:** ~0.11 µs per statement, ~0.52 µs per loop iteration, ~0.5 µs per
    `Dev::Write`, array set or `Math::Sin`; native memcpy 35 µs/MiB.
  - **R76-1 idle short-circuit (66070ab):** with no scenes, no ghosts and the empty packet sent, the tick skips
    snapshot, native checks and renderer state, with a full tick at least once a second. Idle is ~10 µs (was ~170).
    The exactly-one-empty-packet rule is kept.
  - **R76-2 per-object encoded-bytes cache (09162a4):**
    - Each object's wire records are kept as AS strings, rebuilt when the object, its evaluated fields, its
      layer/dash base or the camera change.
    - The body is moved with one additive `D3_CopyBytes` (ABI 0x00010000, spec 03, oracle, loadcheck 37,
      lifecheck `copy_bytes_checks`; DLL draw3d_0100_8e7e31d4).
    - Parity tests: cached == fresh bytes, budget prefix unchanged, canonical golden SHA (DEV 205/0).
    - Live acceptance 13/13 on the cache. mixed512 publish 325 ms → 6 ms.
  - **R76-3 vector pass (441cb2e):** each span vertex and box corner is transformed once. Per frame (DEV): path
    2886 → 1987 µs, box 441 → 380 µs. A static mixed vector scene is pixel-identical across builds (outside the game
    clock). A8 and A3 pass.
  - **R76-4 re-measure (67b61d8, `docs/evidence/perf.md`), DEV build, host load ~16/32:**
    - none 0.032 ms; canonical 4.90 ms; mixed512 18.5 ms at 25 fps (was 257 ms at 2.8 fps); vector 2.86 ms.
    - Same-session A/B: canonical publish is 5237 µs with the cache off vs ~4280 µs with it on. The animated
      follow sphere re-encodes each tick.
  - **R76-5 spec 08 budgets amended to the measured post-fix DEV numbers:**
    - none ≤ 0.05 ms (kept); canonical ≤ 5 ms CPU; mixed512 ≤ 20 ms CPU; vector ≤ 3 ms CPU.
    - The original budgets are v2 targets, and the per-op costs are the rationale.
    - v2 is recorded in specs 08 and 02: DLL tessellation from object descriptors, a per-object transform, and
      eval ≤ ~5 µs/object.
    - `tests/live/perf.py` checks the v1 budgets.
- **R76-5b (6a61ad4).** The R76-1/2 review minors m1–m6 (perf.md idle note, InspectCamera comment, Gather is void,
  spec 02 cache-memory note, cache tests reuse the plugin's DLL handle, golden citation).
- **G-native (c30512a, interstitial for Max).** Native gallery captures on l5: 13 stills and 15 clips, plus 1 pending.
  - **Assets:** `docs/evidence/gallery-native/`, report `.superpowers/sdd/2026-11-19-draw3d-pack/gallery-native-report.md`.
  - **Depth:** marks are not occluded by the world, and marks occlude each other.
  - **Render order:** world < game UI < native marks < Openplanet plugin windows.
  - **Main menu:** draws nothing.
  - **Lag:** 0 frames where the world moved and the mark did not (pan up to 250 px/frame, orbit).
  - **Clips:** 60 fps containers. The distinct rate is 25–40 fps, bounded by the game's own rate.
  - **Pending:** the pause menu. No tool opens it, and Escape did not open it.
  - **Tooling:** `tools/clip.py` captures on the instance's own X display. Driver: `tests/live/gallery_native.py`.
