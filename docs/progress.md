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
