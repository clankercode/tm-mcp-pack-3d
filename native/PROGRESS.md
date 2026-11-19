# Native lane checkpoints

Append new checkpoints below; keep the evidence for earlier checkpoints intact.

## 2026-11-19 — Task 10: DLL core

Implementation: `7c4dd86` on `native-lane`. ABI `0x00010000`; verified artifact `dist/draw3d_0100_6bb2e9c9.dll`. The DLL is hook-free and runs on the first calling thread. The version-1 process registry stores only pinned images and invokes release callbacks outside the table lock. `PROVENANCE.md` records the reference code, including the full mesh context saver copied for the later render pass.

| Export | Task 10 behavior |
| --- | --- |
| `D3_AbiVersion` | **Real:** returns `0x00010000`. |
| `D3_ReleaseAll` | **Real:** synchronously releases every registered image, including the caller, without reading game memory. |
| `D3_Bind` | **Real:** releases earlier bindings, checks pointer/vtable structure and COM identity, creates matching overlay color and depth targets (4× MSAA when supported, otherwise 1×), pins/registers the image, and issues a new token. |
| `D3_BindingInfo` | **Real:** writes state, device/context/swapchain pointers, and the active token. |
| `D3_Detach` | **Real:** synchronously releases this image's resources; repeat detach with the last token is safe and stale tokens are rejected. |
| `D3_SubmitFrame` | **Stub:** checks state/token; a valid call returns `D3_ERR_STATE` with `not implemented in this build`. Does not read the packet. |
| `D3_DrawNow` | **Stub:** checks state/token and performs the real device-loss release transition. With a healthy device, returns `D3_ERR_STATE` with `not implemented in this build`. No draw occurs. |
| `D3_SetOptions` | **Real:** validates and stores MSAA and stats options; MSAA takes effect at target creation. |
| `D3_Stats` | **Real:** writes the ABI record with binding/target metadata and lifecycle/thread counters. Draw and packet counters are not populated by the stubs. |
| `D3_Images` | **Real:** copies whole registry entries up to the caller's byte capacity. |
| `D3_LastError` | **Real:** returns the image's static error string on its owner thread, or null on the wrong thread (the return type is a pointer). |

### RED — before the DLL existed

From the worktree root, `just native-unit native-lifecheck` exited 1 at the first build prerequisite, as expected by the brief:

```text
CMake Error: The source directory "/home/xertrov/src/openplanet/my-plugins/tm-mcp-pack-3d-native/native" does not appear to contain CMakeLists.txt.
error: Recipe `native-build` failed on line 11 with exit code 1
error: Recipe `native-unit` failed on line 5 with exit code 1
```

After compiling the test hosts, but still before implementing the renderer DLL, both direct invocations from `native/` reached the test binary and failed at `LoadLibrary`:

```sh
bash tools/wine-test.sh build/draw3d_unit.exe dist/current.dll build/fake/d3d11.dll build/fake/dxgi.dll
bash tools/wine-test.sh build/draw3d_lifecheck.exe dist/current.dll build/fake/d3d11.dll build/fake/dxgi.dll
```

```text
LoadLibrary(dist/current.dll): 126
FAIL setup line 67: false && ("api.open(argv[1])")
draw3d_unit RED exit: 1
LoadLibrary(dist/current.dll): 126
FAIL setup line 203: false && ("a.open(argv[1])")
draw3d_lifecheck RED exit: 1
```

This is missing-image RED, not an assertion-level failure against a partial DLL.

### GREEN — built DLL under isolated Wine

Command from the worktree root: `just native-all` (exit 0).

| Suite | Summary |
| --- | --- |
| Structural unit | `PASSED: 35 checks, 0 failed` |
| Fake-device lifecheck, including two different DLL paths | `PASSED: 146 checks, 0 failed` |
| Real D3D11 device and hidden swapchain | `PASSED: 16 checks, 0 failed` |
| Loadcheck (two complete load/resolve/unload cycles) | `PASSED: 35 checks, 0 failed` |
| **Total** | **232 checks, 0 failed** |

```text
D3D11CreateDeviceAndSwapChain WARP: 0x00000000
Device refcount before bind=3 after detach=3
cycle 1: verified 11 exports and unloaded
cycle 2: verified 11 exports and unloaded
Export oracle: 11 names match
```

WARP refcount: **3 → 3**. The sorted `objdump` export-name diff was empty, and the address table also contained exactly 11 entries. Full DLL import list from `x86_64-w64-mingw32-objdump -p native/dist/current.dll`:

```text
KERNEL32.dll
msvcrt.dll
```

No `api-ms-win-crt-*` imports were needed.

### Known gaps

- Packet validation/storage and the draw pipelines are later tasks. The shader compiler loader and copied state saver are present but not exercised by the stubbed draw pass. State-restore sentinel coverage and renderer stats collection are deferred.
- Wine verified binding against WARP, not Trackmania/Openplanet or native Windows drivers. The running game and live plugin folder were not touched. Structural validation rejects implausible pointers but cannot prove a COM object is live; the script-side build and stability gates still matter.
- `D3_LastError` cannot return the numeric wrong-thread code under its published signature; it returns null and increments `wrongThreadCalls`. The fixed-size process registry retains up to 64 pinned entries until exit.
- Confirm native redistribution terms before publishing; the reference checkout had no top-level license file.

### Fix round 1

Applied the review against spec clarification `f00da55`. No ABI layouts or export names changed. Stale registry callbacks are skipped and counted in `D3_LastError`; any skip returns `D3_ERR_REGISTRY` after valid callbacks have run. Detach and device loss publish the idle state atomically without needing the table lock; they still release all COM references synchronously. The `D3_DrawNow` device-loss check remains in the stub.

RED used the new tests and the pre-fix `dist/current.dll` (or pre-fix PE checker) from `native/`:

```sh
DRAW3D_WINE_OVERRIDES='d3d11,dxgi=n' bash tools/wine-test.sh build/draw3d_lifecheck.exe dist/current.dll build/fake/d3d11.dll build/fake/dxgi.dll
bash test/check_pe_imports.sh
bash tools/wine-test.sh build/draw3d_real_device.exe dist/current.dll --invalid-swapchain
```

| Review item | RED | GREEN (`just native-all`) |
| --- | --- | --- |
| 1. Validate and retain the callback module | `FAIL releaseall_skips_stale_entry`: `b.ReleaseAll() == D3_ERR_REGISTRY`, `LastError` contains `skipped 1`, and `staleCalls == 0` all failed. | `releaseall_skips_stale_entry PASS`: rejected a callable address from the wrong module and a nonexecutable address in the claimed module; the valid binding was still released. |
| 2. Bound table lock wait; never wait during COM teardown | `contended ReleaseAll: rc=0, 1400 ms`; detach and device loss waited until the test holder released the lock. | `contended ReleaseAll: rc=7, 257 ms`; `lock_timeout_does_not_block_teardown PASS`: registry reads time out and both teardown paths return with balanced COM refs while the lock is still held. |
| 3. Enforce the import allowlist | `FAIL: PE check accepted a forbidden CRT API-set import` | `forbidden CRT API-set import rejected: PASS` |
| 4. Size from `GetDesc` without taking a backbuffer reference | `FAIL bind_uses_swapchain_desc_without_getbuffer`: failed `f.getDescCalls == 1` and `f.getBufferCalls == 0 && f.back.count.adds == 0`, and used the wrong dimensions. | `bind_uses_swapchain_desc_without_getbuffer PASS` |
| 5. Accept zero as a no-op only while unbound | `FAIL stale_token_args`: `a.Detach(0) == D3_OK` after detach. | `stale_token_args PASS`: zero and last issued token are accepted while unbound; zero and stale tokens are rejected while bound. |
| 6. Distinguish a skipped swapchain probe from a pass | `no-swapchain RED: expected 77, got 0`, with device creation succeeding and swapchain creation returning `0x887a0001`. | `no-swapchain exit 77: PASS (forced swapchain failure; real-device run above)`. An unforced exit 77 is reported as `SKIPPED (real-device bind not exercised)`; the unforced run here exercised the real bind. |

Full GREEN run from the worktree root: `just native-all` (exit 0), artifact `draw3d_0100_9b8fb4c0.dll`.

| Suite or gate | Result |
| --- | --- |
| Structural unit | `PASSED: 35 checks, 0 failed` |
| Fake-device lifecheck | `PASSED: 191 checks, 0 failed` |
| Real D3D11/WARP bind and detach | `PASSED: 16 checks, 0 failed`; `D3D11CreateDeviceAndSwapChain WARP: 0x00000000`; `Device refcount before bind=3 after detach=3` |
| Loadcheck | `PASSED: 35 checks, 0 failed`; 11 exports resolved in each of two load/unload cycles |
| **Windows host check total** | **277 checks, 0 failed** |
| PE export oracle and import allowlist | `Export oracle: 11 names match`; empty diff; only `KERNEL32.dll` and `msvcrt.dll` |
| Forced no-swapchain regression | Expected exit 77, PASS |
| Forbidden CRT API-set import regression | PASS |
