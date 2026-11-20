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

## 2026-11-19 — Task 12 fix round 1

Requirements: `.superpowers/sdd/2026-11-19-draw3d-pack/task-12-fix-1.md`. Spec amendments in `8078b16`: chevron depth pull, per-path overlay `newLayer`, `bad_format` durable signal, `gpuMsLast` always 0 in v1, and draw-step failure accounting. Base: `8078b16` on `native-lane`.

Evidence is appended per item as each lands.

### Important 1 — pipelines are built by `D3_Bind`

- **Change.** `prepare_binding` now calls `pipelines_create` after the overlay targets. That builds all four pipelines' shaders, the three input layouts, the five rasterizer states, the six depth-stencil states, the three blend states and the frame constant buffer.
- **Failure.** Any failure returns `D3_ERR_RESOURCE` with the step in LastError. A scoped `PipelinesOwner` inside `PreparedBinding` releases whatever was created. The binding never reaches registration or pinning, and device/ctx/swapchain are released by their `Com<>` owners.
- **Draw path.** `pass_adopt` takes both the overlay and the pipelines, and the draw path no longer creates pipelines. The only device objects still created on demand are the dynamic vertex/segment/dash buffers (grown geometrically) and the composite's resolve texture and view.
- **Fake device.**
  - `test/fake_device.h` and `test/fake_runtime.cpp` now hand out one counted dummy per pipeline-object kind: VS, PS, layout, rasterizer, depth state, blend, buffer.
  - `pixelShaderResult` forces `CreatePixelShader` to fail.
  - `balanced()` covers the dummies.
  - Lifecheck binds compile real HLSL through the isolated prefix's `d3dcompiler_47`; the fake device only receives the bytecode.

Tests:
- Lifecheck `bind_creates_pipelines`: one bind creates 4 VS, 4 PS, 3 layouts, 5 rasterizers, 6 depth states, 3 blends and 1 constant buffer. The 26 pipeline references are all held, and detach returns every fake object to baseline.
- Lifecheck `shader_failure_bind_holds_nothing`:
  - On idle image `a`, a `CreatePixelShader` failure returns `D3_ERR_RESOURCE` with "CreatePixelShader". The image is idle, every fake refcount is at baseline, and the overlay colour/RTV/DSV are back to one reference.
  - On never-bound image `b`, the same failure leaves it **fresh**: not pinned, and the registry image count is unchanged.
  - The same fixture then binds and detaches cleanly.
- Render `bind_compiles_draw_never_does`: `test_seams.compiles` (counts every `D3DCompile` call) rises by exactly 8 at `D3_Bind` (4 pipelines × VS/PS) and by 0 over 5 draws and a missed opportunity.
- Render `state_restore_sentinels`, scenario 2: the shader-creation failure is now forced inside `D3_Bind` with the sentinels bound. The result is `D3_ERR_RESOURCE`, the image idle, and the context snapshot byte-identical. A forced composite-source failure in `DrawNow` takes its place as a draw-path failure, and is also byte-identical.
- Lifecheck `second_image_bind_releases_first` compared `bindCount == 3`. It now compares against `a.stats().binds`, because the new tests add binds of image `a`.

### Minor 1 — resolve texture on SRV failure

- **Change.** `ensure_composite_source` releases both the view and the resolve texture whenever either creation fails, so the next frame rebuilds from scratch. A test seam (`failCompositeView`) fails the SRV once.
- **Test.** Render `composite_source_failure_releases_resolve`. Each D3D11 child object holds one device reference, so the device's reference count measures live objects:
  - a clean first draw on a fresh binding adds +3 (resolve texture, its view, the solid vertex buffer);
  - after a rebind, the forced failure leaves the count unchanged;
  - the retry adds exactly +3 and draws.
- **Mutant.** Removing the release gives `device refs 37 -> 38` after the failure and `+4 vs +3` after the retry: caught (2 failed).

### Minor 2 — no per-frame formatting

`upload` formats its step name (`"Map %s"`, `"CreateBuffer %s"`, `"CreateShaderResourceView %s"`) only inside the failure branches. A successful frame makes no `snprintf` call in the pass.

### Important 2 — chevron depth on depth-sloped cores

- **Change.** In `shaders/stroke.hlsl`, an overlay segment's NDC depth at both ends is pulled toward the camera by `|z1 − z0| / lengthPx × halfWidthPx + 2^-24`, then clamped at 0. That is the spec 02 "Chevron depth" pull, applied in the vertex shader after the near-plane clip. I followed the spec's pull rather than a slope-scaled depth bias.
- **Test.** New render `chevron_on_receding_core`:
  - An opaque core runs from pixel (16, 64) at z 6 to (112, 64) at z 20.
  - Two chevrons, with tips at x 48 and x 96, have arm endpoints carrying the core's depth at their arc-length position: the core's depth under that pixel, solved from the view ray.
  - The test samples 84 pixels along both arms of both marks and across each arm's width, every one over the core band, and asserts each is the mark colour.
  - `chevron_visible_over_opaque_core` (constant z) is kept.
- **Evidence.**
  - RED, with the pull removed from the shader: `chevron covers its full width over a receding core: 58 of 84 sampled pixels hidden`.
  - With the pull: PASS.
  - `chevron_on_receding_core.png` shows both marks complete over the receding core.

### Minor 3 — per-path overlay layer

- **Native.** No change: the stencil ref still advances on `newLayer`, the step's first segment and a core/overlay switch. Spec 03 (8078b16) makes the producer set `newLayer` on each path's first overlay segment.
- **Test.** New render `chevrons_of_two_paths_both_draw`, run once with opaque marks and once with translucent ones. Two consecutive paths (horizontal and vertical cores) have red and blue marks whose arms coincide at (57, 57), and each path's first overlay segment carries `newLayer`.
  - Opaque: (57, 57) is path B's blue; B is drawn over A, not suppressed.
  - Translucent: (57, 57) is premultiplied B over A.
- **Mutant.** Ignoring `newLayer` on overlay segments makes B's mark suppressed by A's stencil, reading red, or A only: caught (4 failed).

### Minor 4 — stencil ref wrap

- **Test.** New render `stencil_sequence_wraps`:
  - Layer 1 (ref 1) covers R1 at alpha 0.5.
  - Layers 2–255 cover a separate R2.
  - Layer 256 wraps: the stencil is cleared and ref restarts at 1. It covers R1 with two triangles that both contain every R1 pixel.
  - R1 must read `a + (1−a)·a` = 0.752: layer 256 blends once over layer 1.
- **Mutants.**
  - Removing the wrap clear: layer 256 is suppressed by layer 1's stale stencil of 1, so R1 reads 0.502. Caught.
  - Single coverage off: R1 reads 0.876 (blended twice). Caught.
- **R2 check.** R2 only checks that layers 2–255 drew, with B in (0.9, 1). Its exact value after 254 fp16 blends depends on the rasterizer's blend rounding: WARP gives 0.9688, while a round-to-nearest model gives 0.9834. So it is a bound, not a value.

### Minor 5 — mirrored camera

- **Test.** New render `mirrored_camera_culls_by_world_winding`. A cube under the normal camera and under a mirrored one (`viewProj[0] = −1`, determinant < 0) shows its white, lit front face at the centre, `0.55 + 0.45·n·l` = 0.81, in both cases. This follows spec 02's winding rule: `(b−a)×(c−a)` outward, in world space.
- **Mutant.** Fixing `FrontCounterClockwise` instead of deriving it from the determinant makes the mirrored camera draw the red back face: 0.55, 0, 0. Caught.

### Minor 7 — heap claim

The test was `warm_pass_does_not_allocate`; it is now `warm_pass_heap_bounded`.

The brief's measurement, 64 frames against 1024 frames, after a 16-frame warm-up:
- 35,056 B over 64 frames;
- 666,208 B and 653,688 B over 1024 frames (two runs).

This scales, at about 650 B per frame, so I bisected it with `DRAW3D_HEAP_BISECT=1`, 512 frames each:

| Loop (512 iterations) | Process heap growth |
| --- | --- |
| `D3_SubmitFrame` only | 0 B |
| `D3_DrawNow` with nothing pending | 0 B |
| `D3_SubmitFrame` + `D3_DrawNow` (full pass) | 357,320 – 369,840 B |
| raw `ctx->Map(WRITE_DISCARD)`/`Unmap` on one dynamic buffer, **no Draw3D code** | 78,616 – 103,872 B |
| raw `mesh_capture_state` + `mesh_restore_state` | 0 B |

So the growth comes from the D3D runtime's `WRITE_DISCARD` buffer renaming under Wine, which the pass triggers with its 4–5 maps per frame. It is not a Draw3D allocation.

It is not a leak. In six consecutive 1024-frame windows, the first grows by 707 KB while the pool fills, and the next five by +23, +105, −108, +133 and −133 KB: a plateau.

The test now:
- warms up for 2048 frames;
- measures 64 frames, then four 1024-frame windows;
- asserts that the net growth over the 4160 frames is under 512 KiB.

A per-frame allocation of even 128 B would add 532 KB, and the pre-plateau rate would add 2.9 MB.

Two runs, after the 2048-frame warm-up:
- 64 frames: +34,960 B.
- 1024-frame windows: −174,800 / +199,272 / −178,296 / −69,920 B; and −174,800 / +195,776 / −174,800 / −73,416 B.
- Net over 4160 frames: **−188,784 B** and **−192,280 B**. PASS.

The pass code itself makes no heap call per frame. Dynamic buffers are reused (geometric growth only), and minor 2 removed the per-frame `snprintf`.

### Minor 6 — sentinel reference counts (G2)

- **Change.** In `state_restore_sentinels`, every baseline (`BASE()`) now also records the reference count of each of the 45 owned sentinel objects, read by an AddRef/Release probe, and every comparison (`SAME_REFS`) checks it. That covers both the snapshot bytes and "no sentinel reference gained or lost", across the successful pass, the bind-time shader failure, the composite-source failure, the too-small buffer, device loss, the empty packet, 50 passes, and ClearState.
- **Mutant.** A restore that keeps one extra rasterizer-state reference: `1 of 45 sentinel refcounts changed` in 5 scenarios. Caught.
- **Known gaps, parked to the live G2 gate (ruling R39), not implemented here:**
  - HS/DS sentinels are null-only, because Wine's compiler can't build `hs_5_0`/`ds_5_0`;
  - class instances are not seeded;
  - D3D11.1 constant-buffer offsets (`*SetConstantBuffers1`) are not saved;
  - OM UAV slots 8–63 (D3D11.1) are not covered.

### Minor 8 — tolerances

- **Instrumentation.** `expect_channel` now records the worst deviation per scenario, measured in LSB (fp16: the spacing at the expected value). `DRAW3D_TOL_REPORT=1` prints it.
- **Measured.** Before tightening, the largest deviation in any scenario was 0.62 LSB, in `chevrons_of_two_paths_both_draw`. The others:
  - `solid_box_readback` 0.30;
  - `translucent_premul_over` 0.48;
  - `stencil_no_double_alpha_at_joint` 0.56;
  - `chevron_visible_over_opaque_core` 0.28;
  - `chevron_on_receding_core` 0.18;
  - `stencil_sequence_wraps` 0.01;
  - `mirrored_camera_culls_by_world_winding` 0.30;
  - `nearer_solid_hides_chevron` 0.52;
  - `composite_each_format` 0.25;
  - `msaa_fallback_1x` 0.02.
- **Change.** Every value comparison in the render suite is now **±1 LSB**; the 2 and 3 LSB tolerances are gone. The "unchanged" comparisons stay exact (0). Three runs passed.
- **Exception.** `stencil_sequence_wraps` R2 is a bound, not a value: it checks that layers drew, while R1 decides single coverage. See minor 4.
- **Mutant.** Scaling the SDR composite encode by 0.995 is caught by `composite_each_format`, `resize_recreates_overlay` and `composite_source_failure_releases_resolve` (7 failed).

### Spec 02 draw-step failure accounting (8078b16)

`state_restore_sentinels` scenario 3 now also asserts that a failed draw step (the forced too-small buffer) leaves `framesDrawn` unchanged and records LastError. The code already behaved this way, since `framesDrawn` counts only a frame whose composite ran.

### Verification — `just native-all`

Command from the worktree root: `just native-all` (exit 0), artifact `draw3d_0100_d46a998a.dll`.

| Suite | Result |
| --- | --- |
| Structural unit | `PASSED: 35 checks, 0 failed` |
| Packet (golden SKIP, unchanged) | `PASSED: 1007 checks, 0 failed` |
| Fake-device lifecheck | `PASSED: 223 checks, 0 failed` (was 193) |
| Real D3D11/WARP bind and detach (now compiles shaders at bind) | `PASSED: 16 checks, 0 failed`; `Device refcount before bind=3 after detach=3` |
| Loadcheck | `PASSED: 35 checks, 0 failed` |
| Render | `PASSED: 422 checks, 0 failed`, 20 scenarios (was 409 checks / 14). The heap test's 64 per-frame CHECKFs became one count. |
| **Total** | **1738 checks, 0 failed** |
| Export oracle / imports | `Export oracle: 11 names match`; `KERNEL32.dll`, `msvcrt.dll` |
| No-swapchain and forbidden-import regressions | PASS |

New render scenarios:
- `chevron_on_receding_core`;
- `chevrons_of_two_paths_both_draw`;
- `stencil_sequence_wraps`;
- `mirrored_camera_culls_by_world_winding`;
- `bind_compiles_draw_never_does`;
- `composite_source_failure_releases_resolve`.

Renamed: `warm_pass_heap_bounded`. New lifecheck scenarios: `bind_creates_pipelines` and `shader_failure_bind_holds_nothing`. New image: `test/render/out/chevron_on_receding_core.png`, which shows two complete `>` marks on a core receding from z 6 to z 20.

## 2026-11-20 — Task 12 fix round 2

Requirements: `.superpowers/sdd/2026-11-19-draw3d-pack/task-12-fix-2.md`. Spec 02 "Chevron depth" as amended in 3689523.

### 1 — far plane: the mark is clipped where its core is

- **Change.** `shaders/stroke.hlsl`: an overlay segment is now clipped at `w = far` in clip space, before its depth is computed and pulled, exactly as the near clip is. A vertex on the far plane (after that clip) is not pulled (`w < far` gate), so the mark's `z = 1` crossing is the core's. Far reaches the shader as `depthMap.w`, set in `pass.cpp` (`FrameConstants::depthMap[3]`, formerly 0).
- **Test.** New render `chevron_far_clip_matches_core`:
  - A steep core from pixel (8, 64) at z 2 to (120, 64) at z 200, far plane 12, so NDC depth changes fastest where it crosses far (x 102.38).
  - One long, shallow mark straddles the crossing: tails at x 72.38 (z < far), tip at x 114.38 (on the core, z > far).
  - It finds the first column with nothing drawn (core or mark) on the core's rows, asserts that column is at most `crossing + 1`, and asserts no pixel is drawn from there on.
  - It asserts the mark draws over its core for the 24 columns before the clip (48 arm-centre pixels).
- **Evidence.**
  - GREEN: `far crossing at x 102.38; nothing drawn from column 103; pixels drawn beyond it: 0`. The 48 arm pixels are present.
  - RED, with the round-1 shader (b16f21f: both ends pulled, no far clip): `nothing (core or mark) drawn past the crossing: first empty column 104 vs 102.38`. The pulled beyond-far vertex draws mark pixels one column past the core's far clip.
  - A variant with only the per-vertex `z < 1` gate (no clip-space far clip) also passes. Both are "beyond-far vertex not pulled" per the spec. The far clip is kept because it ends the mark at the core's clip point exactly, rather than at the pull-shifted interpolation of an unpulled and a pulled end.
- Image: `test/render/out/chevron_far_clip_matches_core.png`.

### 2 — sloped occluder bound

- **Test.** New render `chevron_behind_sloped_solid`:
  - It uses the `chevron_on_receding_core` scene: core z 6 → 20, two chevrons, arm half-width 2 px.
  - An opaque blue solid covers the marks' region (x 30..100, y 48..80), built from 2-px columns. Each column's depth is the core's depth `margin × hw` pixels further back along the line. That is the core pulled toward the camera by `margin` "core-slope half-widths".
  - The half-width is the mark's (2 px), the unit of the pull and of the spec 02 bound ("about 1.5 half-widths").
  - At margin 3 the mark is fully hidden (asserted: 0 of 84 sampled arm pixels present) and the solid's colour is checked. At margin 1 the visible count is only logged.
- **Measured bound** (spec: may show):

  | Shader pull | 3 half-widths nearer | 1 half-width nearer |
  | --- | --- | --- |
  | ×1 (shipped) | 0 of 84 visible | **10 of 84 visible** |
  | ×2 (mutant) | 0 of 84 | 74 of 84 |
  | ×4 (mutant) | 26 of 84, so the assert fails | 84 of 84 |

  The shipped pull shows through a solid 1 half-width nearer (10 of 84 pixels) and never through one 3 half-widths nearer, consistent with the spec's ~1.5 half-width bound. A 4× over-pull is caught by the margin-3 assert.
- Image: `test/render/out/chevron_behind_sloped_solid.png` (the margin-3 frame: the solid covers both marks).

### 3 — the `0.02` threshold at `rt_draw.cpp:198`

**Choice: it is a presence check, not a colour value**, so it is renamed and commented rather than converted to ±1 LSB.

- The sample asked "is the mark here?". A pixel reads either the mark (10/255) or whatever is under or over it (core 200/255, or the solid).
- It is now `kMarkPresentBelow = (10 + 200) / 2 / 255`, halfway between mark and core, used through `mark_present()` / `sample_arms()` by `chevron_on_receding_core`, `chevron_far_clip_matches_core` and `chevron_behind_sloped_solid`.
- The comment says it is excluded from the ±1 LSB colour claim. `chevron_on_receding_core` also gained one real colour check: the tip pixel at (47, 64) is the mark colour within ±1 LSB.
- **The "worst deviation" claim** (minor 8, still `DRAW3D_TOL_REPORT=1`) covers colour comparisons only. Presence thresholds (`kMarkPresentBelow`, `covered()`) and the `stencil_sequence_wraps` R2 bound are not part of it.
  - Measured this round: worst 0.62 LSB (`chevrons_of_two_paths_both_draw`), `chevron_behind_sloped_solid` 0.52, `chevron_on_receding_core` 0.18, `chevron_far_clip_matches_core` no colour comparison.

### 4 — Bind fault coverage: fail the Nth creation

- **Fixture.** `Fake::failCreateAt`: every device creation call (`CreateTexture2D`, `CreateRenderTargetView`, `CreateDepthStencilView` and every pipeline `Create*` via `hand_out`) counts in `Fake::creates`. The one numbered `failCreateAt` fails with `E_OUTOFMEMORY` and hands out nothing.
- **Lifecheck.** New `nth_creation_failure_holds_nothing`. For N = 1..30, every creation step in Bind in order:
  - colour texture, RTV, depth texture, DSV;
  - VS, PS and layout for solid, translucent and stroke, then the composite VS and PS;
  - 5 rasterizer states, 6 depth-stencil states, 3 blend states, the frame constant buffer.

  Each run asserts:
  - Bind returns `D3_ERR_RESOURCE`;
  - LastError names that step;
  - Bind made exactly N creation calls;
  - the fixture is balanced, with every object back at refcount 1 and adds == releases, and holds no pipeline references;
  - the image is as before.

  It runs on idle image a (`idle()` after each N) and on fresh image b (still `D3_FRESH`, unpinned, image count unchanged). Image b's run comes before its first successful bind. Then N = 31 binds after exactly 30 creations and detaches balanced.
- **Compile steps.** Lifecheck runs the shipped DLL with the real compiler, so the compile faults live in the render host instead. New seam `TestSeams::failCompileAt` makes the compile whose count equals it fail with `E_FAIL` and no blob. New render `nth_compile_failure_holds_nothing`, for N = 1..8 (4 programs × VS, PS), asserts:
  - `D3_ERR_RESOURCE` with `compile draw3d_<program>.hlsl <entry>`;
  - exactly N compiles;
  - state `D3_IDLE`;
  - device refcount back at the idle baseline.
- **Evidence.**
  - GREEN: lifecheck `PASSED: 502 checks` (was 223). The render log shows the eight `Bind: 6 (compile draw3d_… (0x80004005): no diagnostic)` lines, then PASS.
  - Mutant: ignoring a `CreateBlendState` failure makes creations 27–29 bind (rc 0) and fail the idle checks. Caught.
  - Mutant: removing both pipeline release paths on failure (`pipelines_create`'s and `PipelinesOwner`'s) leaks from creation 6 (the first PS) on. Caught.
  - Removing only `pipelines_create`'s release is equivalent, because the prepared binding's `PipelinesOwner` releases.

### Verification — `just native-all`

Command from the worktree root: `just native-all` (exit 0), artifact `draw3d_0100_11ce09d7.dll`.

| Suite | Result |
| --- | --- |
| Structural unit | `PASSED: 35 checks, 0 failed` |
| Packet (golden SKIP, unchanged) | `PASSED: 1007 checks, 0 failed` |
| Fake-device lifecheck | `PASSED: 502 checks, 0 failed` (was 223) |
| Real D3D11/WARP bind and detach | `PASSED: 16 checks, 0 failed`; `Device refcount before bind=3 after detach=3` |
| Loadcheck | `PASSED: 35 checks, 0 failed` |
| Render | `PASSED: 460 checks, 0 failed`, 23 scenarios (was 422 / 20) |
| **Total** | **2055 checks, 0 failed** |
| Export oracle / imports | `Export oracle: 11 names match`; `KERNEL32.dll`, `msvcrt.dll` |
| No-swapchain and forbidden-import regressions | PASS |

New render scenarios: `chevron_far_clip_matches_core`, `chevron_behind_sloped_solid`, `nth_compile_failure_holds_nothing`. New lifecheck scenario: `nth_creation_failure_holds_nothing`. New images: `chevron_far_clip_matches_core.png`, `chevron_behind_sloped_solid.png`.
