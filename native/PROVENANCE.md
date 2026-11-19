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

No hooks, patching, or reference scene/mesh rendering code were copied. The
reference checkout had no top-level license file; this record is attribution,
not a license grant. Confirm native redistribution terms before publishing.
