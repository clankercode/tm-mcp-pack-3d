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
