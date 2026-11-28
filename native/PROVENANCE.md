# Native code provenance

Source baseline: `epp-3d@68a60a9` (`68a60a95a7403702d968bd065b01e77443be9461`).
The snapshot is used as source material only; no build-time or runtime
`epp-3d` or `tm-epp-lines` dependency is introduced.

| Draw3D file | Source path at `epp-3d@68a60a9` | Reuse |
| --- | --- | --- |
| `src/com.h` | `src/com.h` | Copied COM ownership types, changed namespace/includes, and added ownership transfer. |
| `src/state_save.cpp` | `src/mesh_state_save.cpp` | Copied the complete mesh saver, changing only the namespace and header name. |
| `src/state_save.h` | `src/mesh_state_save.h` | Copied the corresponding save/restore declarations and owners, changing the namespace. |
| `src/bind.cpp` | `src/core.cpp` | Adapted `address_module` and `runtime_module` to check memory protections and the three `IUnknown` slots before any COM call. |
| `src/registry.cpp` | `src/core.cpp` | Adapted `pin_self` to Win32's permanent `PIN` flag and register only after resource creation succeeds. |
| `src/core.cpp` | `src/internal.h`, `src/core.cpp` | Adapted the `LinesApiScope` in-flight pattern for one callback thread and no unpin. |
| `src/compiler.cpp` | `src/core.cpp` | Adapted lazy `D3DCompile` resolution (`_47`, then `_43`). |
| `CMakeLists.txt` | `CMakeLists.txt` | Adapted C++17 flags, explicit exports, and the no-C++-runtime import discipline. |
| `justfile`, `tools/check-pe.sh` | `justfile` | Adapted MinGW/Ninja build, two-job cap, Wine timeout, and objdump export oracle. |
| `test/harness.h`, `test/loadcheck.cpp` | `test/harness.h`, `test/loadcheck.cpp`, `test/reloadcheck.cpp` | Adapted test counters, image loading and export resolution, and two unpinned unload cycles. |
| `test/real_device.cpp` | `test/reloadcheck.cpp`, `test/render/render_harness.cpp` | Adapted hidden swapchain creation and the real-device driver fallback probe. |
| `src/pipelines.cpp` | `src/lines.cpp` (`lines_create_pipeline`), `src/mesh_draw.cpp` (`mesh_create_pipeline`), `src/mesh_pipeline.cpp` (`mesh_raster_desc`, `mesh_blend_desc`, `kMeshInputElements`) | Adapted the compile-then-create sequence with the compiler's error blob in LastError, the rasterizer/blend descriptions (zero bias, RGB-only write mask) and the linear `R8G8B8A8_UNORM` colour element. New: four pipelines, the stencil single-coverage depth states, and the instanced stroke layout. |
| `src/pass.cpp` | `src/lines.cpp` (`ensure_vb`, `upload_vb`), `src/mesh_draw.cpp` (`create_constant_buffer`), `src/mesh_state_save.cpp` (pass bracketing) | Adapted the geometric dynamic-buffer growth with `Map WRITE_DISCARD` and the capture/restore bracket around the pass. New: the overlay, resize, resolve, composite, stencil sequence and the OM-UAV/predication save. |
| `shaders/common.hlsl`, `shaders/solid.hlsl` | `src/mesh_pipeline.cpp` (`kMeshShader` `vs_main`), `src/lines.cpp` (`kShader`) | Adapted `row_major` viewProj, `mul(float4(p, 1), viewProj)`, `clip.y = -clip.y` and the replaced depth row (here the standard `[0,1]` row of spec 03). Lighting is new (spec 02 wrap light). |
| `shaders/composite.hlsl` | `src/mesh_pipeline.cpp` (`encode_srgb`) | Copied the piecewise sRGB encode; the premultiplied composite is new. |
| `shaders/translucent.hlsl`, `shaders/stroke.hlsl` | none | New. |
| `test/render/render_harness.cpp`, `.h` | `test/render/render_harness.cpp`, `.h` | Adapted the fp16 decode, RowPitch-aware staging readback, sRGB helpers and `unorm_byte`. New: the packet builder, the PNG writer, and the swapchain + test-seam host. |
| `test/render/rt_state.cpp` | `test/render/rt_state_restore.cpp` | Adapted the sentinel shader source and sentinel values (topology, strides/offsets, blend factor, sample mask, stencil ref, NOT_EQUAL depth state, wireframe/cull-front rasterizer, eight-slot thinking). New: one source per stage, the stream-output GS, every slot of all six stages, OM UAVs, scissors, stream-out and predication, and the byte-compared snapshot. |
| `justfile` `native-render` | `justfile` `render` | Adapted the offscreen render recipe, run under this repo's isolated Wine. |

No hooks, patching, Present detours, or reference scene/mesh registry code were copied. The
reference checkout had no top-level license file; this record is attribution,
not a license grant. The baseline is the same author's work (every `epp-3d`
commit is by Max Kaye), so this repository's dual public-domain license
(`UNLICENSE`, `LICENSE-CC0`) covers the adapted native code; see the README.
