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

## 2026-11-19 — Task 11n: packet validation

Native half of Task 11 only; the AS producer (`Tessellate.as`, `Packet.as`) is the other lane. `D3_SubmitFrame` now validates every spec 03 § Frame packet rule, then copies the packet into the image's pending slot. The token and state checks are unchanged: unbound → `D3_ERR_STATE`; stale token → `D3_ERR_ARGS`; wrong thread → `D3_ERR_STATE` plus `wrongThreadCalls++`. `D3_DrawNow` is still the Task 10 stub, apart from device loss. Verified artifact: `dist/draw3d_0100_3433dd3f.dll`, ABI `0x00010000`, export names unchanged.

- **Layout:** `include/draw3d.h` gains the packet constants and the `D3PacketHeader`, `D3SolidVertex`, `D3TranslucentVertex`, `D3TranslucentRange`, `D3StrokeSeg` and `D3DashStyle` structs. `static_assert`s pin the 160/20/16/16/48/16 sizes and the key field offsets.
- **Slot (`src/packet.h`, `src/packet.cpp`):**
  - The DLL owns two `VirtualAlloc` buffers, grown in 64 KiB steps and never keeping the caller's pointer.
  - A submit is copied into the staging buffer and validated there, so the bytes checked are the bytes drawn. Only an accepted packet swaps into `pending`, replacing any unclaimed one.
  - For T12, `bool packet_claim(const PendingFrame **out)` is one-shot: it moves the frame out of the slot, returns the header and section pointers (null for an empty section), and stays valid until the next submit or reset.
  - `release_binding()` calls `packet_reset()`, so detach, rebind and device loss all clear the slot and the `seq` state.
- **Order of checks:**
  1. `bytes > 8 MiB`, then `bytes < 160`, before anything is read.
  2. Readability of `[packet, packet+bytes)`; an unreadable range returns `D3_ERR_ARGS`, the same convention as the other pointer arguments.
  3. Copy, then magic, ABI, `seq`, exact length, vertex counts divisible by 3, header reserved fields, header floats, `nearZ`/`farZ`.
  4. Per record: floats; reserved fields and unknown flag/cap/kind bits; `normal.w == 0`; range alignment, divisibility and exact once-in-order coverage; `dashIndex`.
- **Length math:** checked 64-bit arithmetic. Each term is below 2^32 × 48, so the 64-bit sum cannot wrap, and 32-bit wraps are tested.
- **ABI:** a packet is accepted with the same `MM` and an `mm` no newer than the image's (spec 03 § Versioning). A patch level does not change the layout.
- **Floats:** finiteness is a bit test, so it holds under any compiler flags.
- **Rejections:**
  - every rejection writes `packet: <field>: <rule> (offset N)` to `D3_LastError`, e.g. `packet: translucentRanges[1].firstVertex: ranges overlap at 0, expected 3 (offset 400)`;
  - the size and pointer rules have no field offset;
  - each one increments `D3Stats.packetsRejected`.
- **Acceptance:** sets `packetsAccepted`, `lastPacketBytes`, `solidVerts`, `translucentVerts` and `strokeSegs`. Token and state errors are not counted as packet rejections.
- **Tests (`test/unit/packet_test.cpp`):**
  - A C++ `PacketBuilder` writes spec-conformant packets (ruling R18). The default packet uses every section, both range flags, dashed and undashed strokes, and caps.
  - Rejections go through the built DLL, and each one checks the return code, rule text, byte offset and the stats deltas.
  - The DLL has no claim export, so the slot tests run the host's own link of the same `packet.cpp`.
  - `over_8mib_rejected` puts the 160-byte header at the end of a committed page followed by a reserved page, so any read past the header would fault.
  - `decode_golden_if_present` reads `../tests/golden/canonical.packet` from `native/`. When it is absent the test prints SKIP and passes; the AS lane adds the file.
- **Wiring:**
  - `CMakeLists.txt` adds `src/packet.cpp` to the DLL and builds `draw3d_packet.exe`, which links only `packet.cpp`.
  - `native-unit` runs it, so `native-all` includes it. The root justfile is unchanged.
  - `lifecheck`'s `stale_token_args` now expects `SubmitFrame(nullptr, 0, token)` to return `D3_ERR_PACKET` (header too short), not the stub's `D3_ERR_STATE`.

### RED — against the Task 10 stub

The new test hosts were built with the validator still stubbed: `packet_submit` returned `D3_ERR_STATE` with `not implemented in this build`, and `D3_SubmitFrame` behaved exactly as in Task 10. Run from `native/`:

```sh
DRAW3D_WINE_OVERRIDES='d3d11,dxgi=n' bash tools/wine-test.sh build/draw3d_packet.exe dist/current.dll build/fake/d3d11.dll build/fake/dxgi.dll ../tests/golden/canonical.packet
```

```text
exact_length_required FAIL
vertex_counts_div3 FAIL
ranges_cover_exactly_once FAIL
dash_index_bounds FAIL
reserved_nonzero_rejected FAIL
nonfinite_rejected FAIL
stale_seq_rejected_pending_untouched FAIL
over_8mib_rejected FAIL
near_far_ordering FAIL
magic_and_abi_rejected FAIL
short_or_unreadable_rejected FAIL
claim_is_one_shot FAIL
bind_detach_and_device_loss_reset_sequence FAIL
decode_golden_if_present SKIP (../tests/golden/canonical.packet not present)
decode_golden_if_present PASS
FAILED: 991 checks, 326 failed
FAIL exact_length_required line 134: length: 512 bytes, counts give 528
  rc=3 LastError="not implemented in this build"; want 5 "length: 512 bytes, counts give 528" (offset 128)
FAIL stale_seq_rejected_pending_untouched line 318: seq: stale, 10 <= last accepted 10
  rc=3 LastError="not implemented in this build"; want 5 "seq: stale, 10 <= last accepted 10" (offset 8)
```

### Mutation check

Each validator mutant was rebuilt into the DLL and run through the packet suite. All were caught, and the restored source passes again with 1007 checks.

| Mutant | Caught by |
| --- | --- |
| `seq <=` → `<` | `stale_seq_rejected_pending_untouched` (6 failed) |
| rejection clears the pending slot | `stale_seq_rejected_pending_untouched` (1 failed) |
| `dashIndex >=` → `>` | `dash_index_bounds` (4 failed) |
| infinities accepted (NaN only) | `nonfinite_rejected` (218 failed) |
| gaps between ranges accepted | `ranges_cover_exactly_once` (2 failed) |
| no 16-byte section alignment | all 13 packet scenarios (298 failed) |
| 32-bit length arithmetic | `exact_length_required` (2 failed) |
| no 8 MiB check | `over_8mib_rejected` (4 failed) |
| `reserved0` ignored | `reserved_nonzero_rejected`, `stale_seq_rejected_pending_untouched` (22 failed) |

I also checked the golden path with a temporary 288-byte spec-conformant probe at a Wine path. The valid probe decodes: `golden build\golden-probe.packet: 288 bytes, seq 7, solid 3, translucent 0 in 0 ranges, strokes 1, dashes 1`, PASS. Corrupting it makes the test fail with the rule text. The probe was deleted afterwards and is not committed.

### GREEN — `just native-all`

Command from the worktree root: `just native-all` (exit 0), artifact `draw3d_0100_3433dd3f.dll`.

| Suite or gate | Result |
| --- | --- |
| Structural unit | `PASSED: 35 checks, 0 failed` |
| Packet validation and pending slot (14 scenarios; golden SKIP) | `PASSED: 1007 checks, 0 failed` |
| Fake-device lifecheck | `PASSED: 191 checks, 0 failed` |
| Real D3D11/WARP bind and detach | `PASSED: 16 checks, 0 failed`; `D3D11CreateDeviceAndSwapChain WARP: 0x00000000`; `Device refcount before bind=3 after detach=3` |
| Loadcheck | `PASSED: 35 checks, 0 failed`; 11 exports resolved in each of two load/unload cycles |
| **Windows host check total** | **1284 checks, 0 failed** |
| PE export oracle and import allowlist | `Export oracle: 11 names match`; empty diff |
| Forced no-swapchain regression | Expected exit 77, PASS |
| Forbidden CRT API-set import regression | PASS |

Full DLL import list from `x86_64-w64-mingw32-objdump -p native/dist/current.dll`:

```text
KERNEL32.dll
msvcrt.dll
```

### Known gaps

- The canonical golden packet does not exist yet, so `decode_golden_if_present` SKIPs in this run. When the AS lane adds `tests/golden/canonical.packet`, the same test decodes it through the DLL and through the slot.
- Spec 03 lists the checks but not their order, or which field a multi-field rule should name. This image uses the order above, and it reports the first failing field only.
- Validation is per field and per range; it does not check geometry limits (300 K solid, 200 K translucent, 64 K stroke segments). Spec 04 § Limits puts those on the producer; the decoder enforces only the 8 MiB limit.
- The flag, cap and dash-kind bits that the spec doesn't define are treated as reserved and must be zero. The `layer` byte and colour bytes are not range-checked, because every value is valid.
- No AngelScript changed, so the openplanet-lsp check did not apply.

## 2026-11-19 — Task 12: pipelines, pass and composite

`D3_DrawNow` now runs the real pass (spec 02 § Pass order):
- device-loss check first;
- the one-shot claim;
- the backbuffer and its RTV, held only inside the call;
- full state save, overlay resize, then solid → opaque stroke cores → their chevrons → translucent ranges → halos, translucent cores and chevrons;
- resolve, then the composite, then restore.

Verified artifact: `dist/draw3d_0100_17237627.dll`.

New files:
- `src/pipelines.{h,cpp}`, `src/pass.{h,cpp}`, `src/test_seams.h`;
- `shaders/{common,solid,translucent,stroke,composite}.hlsl`, embedded at build time by `tools/embed-shaders.cmake` and compiled through the dynamically loaded `d3dcompiler_47`/`_43`;
- `test/render/{render_harness.{h,cpp},rt_draw,rt_frame,rt_state,rt_dll}.cpp`;
- the `native-render` recipe, which `native-all` now includes (root justfile too).

`bind.cpp` keeps creating the overlay at `D3_Bind`; that code moved into `create_overlay` so the pass can recreate it on resize. `packet.cpp`/`packet.h` are unchanged.

Decisions the spec leaves open:
- **Lazy pipelines.** Shaders, states and dynamic buffers are created at the first non-empty draw of a binding, not in `D3_Bind`. They are released with the binding (detach, rebind, device loss). The counting fake device used by lifecheck therefore still sees only bind-time calls. A creation failure returns `D3_ERR_RESOURCE` with the step in LastError, the binding is kept, and creation is retried at the next draw.
- **Winding and light.**
  - The front face is the one whose numeric `(b−a)×(c−a)` points outward. The pass picks `FrontCounterClockwise` from the sign of the camera's 3×3 (clip x, flipped y, w), so the rule holds for either camera handedness.
  - The light is `normalize(−right + up − forward)` from the inverse of that 3×3, so it comes from the camera's upper left.
  - A zero solid normal means unlit.
  - Task 11a's tessellator must use the same winding and light, so it is a contract to confirm there.
- **Strokes.**
  - One instance per `StrokeSeg`; `SV_VertexID` expands it to 102 vertices: the body quad, a start disc (round join or cap) and an end cap.
  - The segment is clipped at `w = near` before the divide; a cut end gets no cap.
  - An arrow is base `3×w`, height `2.6×w`, with the core ending at its base. A dot has diameter `2×w`.
  - Dashes are computed in the pixel shader from interpolated `s` and the dash style's on/off/phase. The style is a `Buffer<uint4>` SRV, and dash kind 1 (chevron) never discards.
- **Stencil sequence.**
  - `ref` advances at `newLayer`, at the first segment of each stroke step, between a core and its overlay chevrons, and for each singleCoverage range.
  - It clears the stencil and restarts at 1 when it would pass 255.
- **Composite.**
  - Encoding follows the spec 02 table per backbuffer format. Any other format composites nothing, returns `D3_OK` and sets LastError `bad_format:<fmt>`.
  - Status reads that reason. D3Stats has no reason field and the layout is unchanged, so `backbufferFormat` reports the format.
- **State restore.** The copied full saver brackets the pass. `pass.cpp` adds a save of output-merger UAVs and predication, which binding a render target can disturb and the saver does not cover. The pass also binds a null GS/HS/DS.
- **D3Stats.**
  - Counters: `drawOpportunities`, `framesDrawn` (the composite ran), `missedOpportunities` (no pending packet), `resizes`, `deviceLost`.
  - Targets: `msaa`, `overlayW`/`overlayH`, `backbufferFormat`.
  - `cpuUsLast` is measured. `gpuMsLast` stays 0, since there are no timestamp queries in v1.

### RED — against the Task 10 stub

The render host was built with a temporary `DRAW3D_RED_STUB` define. It made `D3_DrawNow` return the Task 10 stub's `D3_ERR_STATE` "not implemented in this build" after the device-loss check, and was removed after this run. The command, from `native/`:

```sh
bash tools/wine-test.sh build/draw3d_render.exe dist/current.dll 'build\render-out'
```

```text
bound: overlay 128x128 msaa 4
solid_box_readback FAIL
translucent_premul_over FAIL
stencil_no_double_alpha_at_joint FAIL
chevron_visible_over_opaque_core FAIL
nearer_solid_hides_chevron FAIL
caps_and_dashes FAIL
composite_each_format FAIL
one_shot_claim FAIL
resize_recreates_overlay FAIL
msaa_fallback_1x FAIL
unknown_format_skips FAIL
warm_pass_does_not_allocate FAIL
state_restore_sentinels FAIL
dll_draws_into_swapchain_buffer FAIL
FAILED: 384 checks, 244 failed
FAIL solid_box_readback line 20: submit 0 draw 3 (not implemented in this build)
FAIL solid_box_readback line 37: unlit solid, encoded for UNORM: (40,40).R = 64, expected 229 +- 1
FAIL one_shot_claim line 31: first draw covers the box: 0 px
```

The first RED attempt crashed the host when a test read an un-read-back target. Reads now return 0 out of range, and the host sets `SEM_NOGPFAULTERRORBOX`, so a crash ends the run instead of waiting out Wine's timeout.

### GREEN — `just native-all`

Command from the worktree root: `just native-all` (exit 0), artifact `draw3d_0100_17237627.dll`.

| Suite or gate | Result |
| --- | --- |
| Structural unit | `PASSED: 35 checks, 0 failed` |
| Packet validation and pending slot (golden SKIP, unchanged) | `PASSED: 1007 checks, 0 failed` |
| Fake-device lifecheck | `PASSED: 193 checks, 0 failed` |
| Real D3D11/WARP bind and detach | `PASSED: 16 checks, 0 failed`; `Device refcount before bind=3 after detach=3` |
| Loadcheck | `PASSED: 35 checks, 0 failed` |
| **Render (new, 14 scenarios)** | **`PASSED: 409 checks, 0 failed`** |
| **Windows host check total** | **1695 checks, 0 failed** |
| PE export oracle and import allowlist | `Export oracle: 11 names match` |
| Forced no-swapchain regression | expected exit 77, PASS |
| Forbidden CRT API-set import regression | PASS |

Changes to the lifecheck:
- `stale_token_args` asserted the Task 10 stub text. It now asserts the real contract: a `DrawNow` with nothing pending returns `D3_OK`, counts one missed opportunity, and never calls `GetBuffer`.
- It gains 2 checks, for 193 in all.

Render scenarios. The host links the image sources with `DRAW3D_TEST_SEAMS` and binds a real WARP device and a hidden swapchain under the isolated Wine. Each scenario draws into an offscreen "backbuffer" through the test-only `test_draw_to`, then reads pixels back through a staging texture. Only interior pixels are checked, within ±1 LSB, or ±2–3 fp16 steps where two blends stack.

| Scenario | Checks |
| --- | --- |
| `solid_box_readback` | An unlit solid box gives exactly `sRGBEncode(linear)` codes in R8G8B8A8_UNORM, and the outside is unchanged. Backbuffer alpha keeps its 0.4 clear. A lit cube's front face equals `0.55 + 0.45·n·l`, and its back faces are culled. |
| `translucent_premul_over` | Premultiplied ONE/INV_SRC_ALPHA gives the expected values for back only, front only and front over back. Over a grey B8G8R8A8 backbuffer, the result is `a·enc(P/a) + (1−a)·bg`. A nearer solid hides a translucent fill. |
| `stencil_no_double_alpha_at_joint` | A two-segment translucent path has the same alpha at the joint and in its round join as along each segment. A halo layer and a core layer do composite over each other. A singleCoverage range draws once where a plain range draws twice. |
| `chevron_visible_over_opaque_core` | A chevron mark at exactly the core's depth is visible (LESS_EQUAL), both opaque and translucent. |
| `nearer_solid_hides_chevron` | A nearer solid hides the opaque and translucent chevron marks, while the mark outside the solid stays visible. |
| `caps_and_dashes` | The arrow tip lands on the path end, wider than the core. A dot cap has diameter 2×w. Dash on/off follows `s`. A segment through the camera is clipped at the near plane, with no pixel mirrored to the other half of the screen. |
| `composite_each_format` | R8G8B8A8, B8G8R8A8 and R10G10B10A2 UNORM, R8G8B8A8 and B8G8R8A8 UNORM_SRGB, and R16G16B16A16_FLOAT each match the composite table within 1 LSB at alpha 1. At alpha 0 all four channels are unchanged, and backbuffer alpha is never written. |
| `one_shot_claim` | A second DrawNow without a submit draws nothing; the counters show +2 opportunities, +1 drawn, +1 missed. Only the newer of two submits is drawn, and a newer empty packet supersedes geometry. |
| `resize_recreates_overlay` | A 200×150 backbuffer recreates the overlay inside DrawNow (`resizes` +1) and draws beyond the old 128×128. The same size again does not recreate, and returning to 128 recreates once. |
| `msaa_fallback_1x` | MSAA 1 binds a 1× overlay and composites without a resolve, with hard edges. At 4×, a slanted edge shows resolved partial coverage. |
| `unknown_format_skips` | R16G16B16A16_UNORM returns `D3_OK` with LastError `bad_format:11`, draws nothing, is not counted as drawn, and leaves the binding usable. |
| `warm_pass_does_not_allocate` | 64 steady frames after warm-up: no target recreation, 64 frames drawn, and `cpuUsLast` measured. The pass code itself allocates nothing: buffers grow geometrically, and every upload is one `WRITE_DISCARD` map. The process heap moved 35,496,437 → 35,521,477 bytes over those frames; that growth is attributed to Wine/WARP internals and recorded only as a coarse number. |
| `state_restore_sentinels` (G2) | See below. |
| `dll_draws_into_swapchain_buffer` | The shipped DLL, with no seams, binds the same device. `D3_DrawNow` composites into the swapchain's real buffer 0, and the backbuffer's reference count is equal before and after the call. A second DrawNow is a miss, and detach releases the device. |

G2 sentinel check:
- Distinct sentinels are bound in every slot:
  - IA: layout, LINESTRIP_ADJ, vertex buffers in slots 0, 1 and 5 with strides and offsets, a 32-bit index buffer at offset 4.
  - Shaders: VS, PS, GS, CS. The GS is a real stream-output geometry shader built from VS bytecode.
  - Per stage: constant buffers, SRVs and samplers in VS/PS/GS/HS/DS/CS, including an SRV aliasing the backbuffer in PS slot 5 and CS slot 3.
  - Output: a stream-out target; three viewports and two scissor rects; a wireframe/cull-front/biased rasterizer; a blend state with factor and sample mask 0x0f0f0f0f; a NOT_EQUAL stencil state with ref 0x2a; three RTVs, a DSV and two OM UAVs; CS UAVs; and an occlusion predicate.
- After each step, a snapshot of every slot of all six stages, IA, SO, RS, OM and predication is compared byte for byte (memcmp). The steps are:
  1. a real pass that draws more than 4000 px;
  2. forced shader-creation failure (`D3_ERR_RESOURCE`, "CreatePixelShader", nothing composited);
  3. a too-small packet buffer at the translucent upload, after solid and stroke draws had already run;
  4. a device-loss injection at the stroke upload (`D3_ERR_DEVICE_LOST`, image idle, `deviceLost` +1);
  5. an empty packet;
  6. 50 passes against sentinels bound once;
  7. a pass over a `ClearState` context, where every slot stays null.
- The forcing seams exist only under `DRAW3D_TEST_SEAMS`; `dist/current.dll` does not contain them.
- **Gap:** Wine 10's HLSL compiler (vkd3d) rejects `gs_5_0`, `hs_5_0` and `ds_5_0` syntax (`Unknown modifier "TriangleStream"`, `"InputPatch"`, `"OutputPatch"`). The GS sentinel therefore comes from `CreateGeometryShaderWithStreamOutput`, but HS and DS are checked only as null-preserved. The reference suite has the same gap. A precompiled HS/DS blob, or a Windows run, would close it.

Mutation check: each mutant was built into the render host and caught; the restored sources pass again with 409 checks.

| Mutant | Caught by |
| --- | --- |
| no OM UAV / predication restore | `state_restore_sentinels` (5 failed) |
| restore skipped on failure paths | `state_restore_sentinels` (3 failed) |
| chevron overlay depth `LESS` instead of `LESS_EQUAL` | `chevron_visible_over_opaque_core` (6 failed) |
| single-coverage stencil disabled | `stencil_no_double_alpha_at_joint` (1 failed) |
| composite writes alpha (mask ALL) | `solid_box_readback`, `composite_each_format` (7 failed). This mutant first survived, because the backbuffers were cleared to alpha 1. The test now clears to 0.4. |
| SDR composite skips the sRGB encode | `solid_box_readback`, `translucent_premul_over`, `composite_each_format` (38 failed) |

### Imports and oracle

```text
x86_64-w64-mingw32-objdump -p native/dist/current.dll | grep "DLL Name"
	DLL Name: KERNEL32.dll
	DLL Name: msvcrt.dll
Export oracle: 11 names match
```

There is still no static `d3dcompiler`, `d3d11` or `dxgi` import. Every D3D call is virtual, and the compiler is loaded at the first draw and freed right after pipeline creation.

### Render-test images

`just native-render` writes PNGs to `build/render-out` (the sandbox's writable tree) and copies them to `test/render/out/`, which is gitignored. FLOAT targets are sRGB-encoded for viewing.
- `solid_box_readback.png`: the unlit red solid box (codes 229/96/56) composited into an R8G8B8A8_UNORM backbuffer cleared to 25% grey.
- `translucent_premul_over.png`: a translucent blue quad behind a translucent red quad, blended over a 50% grey B8G8R8A8 backbuffer. The overlap shows front-over-back in encoded space.
- `stencil_no_double_alpha_at_joint.png`: a 40%-alpha green L-shaped screen path, one layer, with a round join. The corner is the same green as both arms; there is no darker joint.
- `chevron_visible_over_opaque_core.png`: a light-grey opaque core with a dark `>` chevron drawn on it at the same depth.
- `msaa_fallback_1x.png`: a white box with a translucent blue band across its top, at 1× with hard edges.

### Known gaps

- HS/DS sentinels are null-only under Wine (see above).
- `gpuMsLast` is 0: no timestamp queries.
- The winding and light conventions above are this DLL's contract. The AS tessellator (Task 11a) must produce outward `(b−a)×(c−a)` winding and expect the light from the camera's upper left.
- With no new AngelScript, the openplanet-lsp check did not apply.
