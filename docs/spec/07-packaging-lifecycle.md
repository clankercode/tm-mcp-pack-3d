# 07: Packaging, build and lifecycle

## Repository layout

```
tm-mcp-pack-3d/
  info.toml                    # canonical manifest; staged with generated edits
  build.sh                     # dev | release-check | native | test-native
  justfile                     # thin wrappers over build.sh and the test runners
  README.md  AGENTS.md  LICENSE (Unlicense, first-party AngelScript only; see PROVENANCE for native)
  docs/brief/  docs/spec/
  src/                         # AngelScript, staged flat into the plugin folder
    Main.as  Api.as  Validate.as  Schemas.as  Scenes.as  MapEpoch.as  Paths.as  Clock.as  Frame.as
    Camera3D.as  Tessellate.as  Native.as  Vector.as  Callouts.as  Pack.as  StatusUI.as
    Settings.as  *_Test.as     # deterministic [Test] companions next to their feature file
    Exports/Draw3D.as  Exports/Draw3DBuild.as
  native/
    CMakeLists.txt  include/draw3d.h  src/*.cpp  shaders/*.hlsl
    test/unit/*.cpp  test/render/*.cpp  test/loadcheck.cpp  test/lifecheck.cpp
    exports.oracle             # the export table, checked on every build
    PROVENANCE.md              # every file copied from epp-3d, with source path and commit
    dist/                      # build output (not tracked)
  tests/
    parity/*.json              # export-vs-MCP corpus
    validation/*.json          # invalid-input corpus with expected code and path
    fixtures/draw3d-consumer/  # a dependent plugin used by parity and lifecycle tests
    live/*.py                  # live conformance runner (MCP adapter and tools/call.py)
```

## Native build

- Toolchain: `x86_64-w64-mingw32-g++`, CMake and Ninja, `-j 2` (as in the reference), C++17, `-O2`,
  `-static-libgcc -static-libstdc++`, no exceptions or RTTI on the draw path. Static imports are limited
  to `KERNEL32.dll` and `msvcrt.dll`; `d3dcompiler_47.dll` is loaded dynamically. `native/test/loadcheck`
  asserts the import table.
- Shaders: compiled at runtime from embedded HLSL, as in the reference.
- Output name: `draw3d_<abiMajor><abiMinor>_<hash8>.dll`, where `hash8` is the first 8 hex digits of the
  SHA-256 of the DLL bytes. A new build therefore always has a new file name, and a running game, which
  keeps every bound image pinned, never sees a file change under a name it has loaded.
- Gates run on every native change: `just native-unit` (pure logic: packet validation and exact length,
  ranges, sort keys, stroke, cap and dash math, the matrix recipe), `just native-render` (offscreen D3D11
  under Wine: readback of every pipeline and the composite for each backbuffer format, the stencil rule,
  state restore with sentinels, resize, bind fixture), `just native-lifecheck` (bind, detach, rebind, `D3_ReleaseAll` and a second image taking over, with a
  counting fake device: zero COM references after every release; see `08-validation.md`), and `just native-loadcheck` (load, resolve
  every oracle export, unload, twice).

## Plugin staging

`./build.sh dev` and `./build.sh release-check` share these steps:

1. Build the DLL if `native/` changed (by content hash), and run the native gates.
2. Resolve the destination: `$PLUGINS_DIR/tm-mcp-pack-3d/`. For `dev`, the destination must be the
   running game's `IO::FromDataFolder("Plugins/tm-mcp-pack-3d/")` (checked through
   `tm-control-mcp/tools/call.py` before reloading). A mismatch aborts the reload, so the DLL path the
   plugin computes always points at the tree that was staged.
3. `rsync -a --delete --filter='P /bin/' --exclude='/bin/' src/ <dest>/`. The protect filter keeps `bin/`
   from being deleted on the receiving side.
4. Copy the canonical `info.toml` to `<dest>/info.toml`. For `dev`, replace `#__DEFINES__` with
   `defines = ["DEV"]` and add the display-name suffix " (Dev)"; for `release-check`, remove the
   `#__DEFINES__` line. This follows `tm-mcp-pack-visual/build.sh`.
5. Copy `native/dist/draw3d_*.dll` into `<dest>/bin/` **only if no file of that name exists**. Write
   `<dest>/bin/current.txt` with that name. Old DLLs are pruned from `bin/` only when no `Trackmania.exe`
   process has them mapped (checked through `/proc/<pid>/maps`, as in `epp-3d/tools/install_dll.py`).
6. Verify the exact bytes: `diff -qr --exclude=bin --exclude=info.toml src/ <dest>/` must report no
   differences; `<dest>/info.toml` must equal the generated manifest; and `sha256sum` of the DLL named by
   `current.txt` must equal the artifact in `native/dist/`.
7. `openplanet-lsp check --plugins-dir $PLUGINS_DIR --plugins-dir <my-plugins> <dest>`. Errors stop the
   build.
8. `dev` only: a **managed reload** (§ Managed reload).

`release-check` then zips a clean copy of the staged tree that contains, under `bin/`, only the DLL named
by `current.txt` and `current.txt` itself, for moving between the owner's machines. It is never uploaded.

## Loading the DLL

At plugin start, **before anything else native**, `Native.as` releases any binding a previous script
generation left behind, if a Draw3D image is already resident in this process:

- If `bin/current.txt` names an artifact and `Import` is available, `Import::GetLibrary` on that path
  returns the already-mapped image if there is one (it is pinned, so it was never unloaded) and
  `D3_ReleaseAll()` releases every registered binding, in this image and in older builds. This needs no
  build profile and reads no game memory, so it runs on every build, even one that will stay in
  `vector`. An image that was never bound has nothing to release.
- After a crash of the previous generation or an unload that skipped `OnDisabled`, this is what frees the
  leftover binding. It runs whether or not any scene exists.

Native rendering then starts only when a frame has visible native content:

1. **Signature mode.** If `Import` or `Dev` is unavailable, use `vector` with `signature_mode`. Nothing
   else in this list runs. (Nothing native can have been bound in that case either.)
2. **Build profile** (`02-renderer.md` § Binding). Unknown build: `vector` with `unsupported_build`.
3. **Eligibility** (`02-renderer.md` § Draw path). Not eligible: `vector` with `gate_failed:G<n>`.
4. **Artifact.** Read `bin/current.txt` — from the plugin folder for a folder install, or through
   `IO::FileSource` (plugin-relative, reads the zip's contents) for a `.op` install. The name must match
   `^draw3d_[0-9a-f]{4}_[0-9a-f]{8}\.dll$`; otherwise `dll_missing`. The named file must resolve:
   - **Folder install**: `bin/<name>` in the plugin folder.
   - **Zip install (R98)**: `LoadLibrary` cannot open a DLL inside a zip, so the DLL is extracted once
     into the plugin's own storage folder and loaded from there. Target `IO::FromStorageFolder("bin/<name>")`;
     when the target is missing, read `bin/<name>` from the zip, write it to `<target>.tmp`, check the
     written size matches the zip entry, then move it onto the target. An existing target is **never
     overwritten**: the name carries the content hash's first 8 hex, so "exists" means "the same bytes",
     and a pinned earlier generation may have the file mapped. Any failure — unreadable listing, bad
     name, unreadable DLL, unwritable/mismatched/movable tmp — is `dll_missing` with a specific log
     line; the loader never throws and uses no `Dev::` memory on this path (`IO`/`MemoryBuffer` only).
     Pruning non-current extracted DLLs is not implemented (they are content-addressed and ~100 KB each).
5. `Import::GetLibrary(path)` — the storage path for a zip install. Null means `dll_missing`. Resolve every
   export in the oracle list; a missing export means `abi_mismatch`. Check `D3_AbiVersion()`.
6. **Stability window**, then `D3_Bind` from `Render()` in the same call as the last pointer sample
   (`02-renderer.md` § Binding). Any error: `vector` with `bind_failed:<detail>`.
7. Keep the token, and start submitting and drawing.

## Plugin lifecycle

| Event | Actions |
|---|---|
| `Main` | Load settings; release leftover native bindings (§ Loading the DLL); register the MCP pack; start the `UpdateSceneEngine` publish coroutine. The DLL is not bound yet. |
| `OnEnabled` | Same as `Main`, idempotently. |
| `Update(dt)` | Convert `dt` (milliseconds) to seconds once; advance clocks; expire TTLs; check owners and the map epoch; registration reconciliation once per second. |
| `OnDisabled`, `OnDestroyed` | Clear all scenes; `D3_Detach(token)` (synchronous, releases everything); unregister the pack. Each step is guarded against running twice. |

### What a reload does to the DLL

- `D3_Detach` clears the pending packet and releases every COM reference and D3D object, including the
  cached scene-depth view and its reference to the game's depth texture. The image stays pinned and idle;
  it has no hook, so nothing calls into it. The world layer adds no hook, so reload and unload are unchanged
  (R78).
- The next generation releases leftovers at start, loads the same path, gets the same image, and binds it
  again with the full checks (§ Loading the DLL).
- With a **new build**, the new image's `D3_Bind` releases the old image's binding if one is still held,
  then binds. The old image stays mapped and idle.
- A **disabled** plugin leaves an idle image: pinned and holding nothing.
- Pinned images are never unloaded, so `bin/` must not delete or overwrite a DLL a running game has
  mapped (§ Plugin staging, step 5).

### Pack registration

- `RegisterToolPackEx(builder, options)` with per-tool annotations and output schemas. Store `output.pack`
  and `output.generation`.
- On `pack_already_registered`: read `ListToolPacks().output.packs` and find the entry with `id ==
  "Draw3D"`. If its `plugin` equals this plugin's id, re-register with `{"replace": true,
  "expectedGeneration": <that entry's generation, unchanged, as a JSON string>}`. If the entry disappeared,
  register without the replacement fields. If another plugin owns it, report a collision in Status and
  leave it alone; try again when the prefix is free.
- On `stale_generation`: re-read and decide again. On `pack_busy`: retry at the next reconciliation tick.
- Reconciliation (once per second, from `Update`) repairs a missing registration **while this plugin stays
  loaded**: if tm-control-mcp is enabled and `ListToolPacks` doesn't show `Draw3D` owned by this plugin,
  register again.
- Unregister: `UnregisterToolPack(pluginId)`, which drops every pack this plugin owns.

### tm-control-mcp reloads

tm-control-mcp is a **required** dependency, so reloading it unloads this plugin as well
(`tm-control-mcp/docs/call-recovery.md`). Every scene is lost, including `scope:"session"` scenes. A
managed reload of the bridge restores this plugin afterwards; on its restart, it binds its DLL again and
registers its pack. Scenes are not restored. Consumers see `no_such_scene` and re-create them.

### Managed reload

`build.sh dev` performs a managed reload, so that required dependents are not lost:

1. Before unloading, snapshot the currently loaded plugins that transitively require this plugin (for
   example the parity fixture or `tm-mcp-pack-presentations`), with their enabled state, through
   `ControlPlugin {"action":"status"}`.
2. Load this plugin's staged folder (`ControlPlugin {"action":"load","id":"tm-mcp-pack-3d"}`), and read
   the fresh `Openplanet.log` window for `Loaded plugin 'tm-mcp-pack-3d'` with no later compile error.
3. Only after a successful load, restore the snapshot in provider-before-consumer order, preserving
   enabled state. Keep the snapshot across a failed attempt so a retry can restore it.

## Coexistence with EppLines and epp-3d

Draw3D installs no hook and patches nothing, so it cannot interfere with another plugin's hooks, and a
hook installed or removed by EppLines cannot reach Draw3D code. The two meet only on the device:

- Both draw into the same backbuffer in the same frame. Which one draws on top depends on where EppLines'
  Present hook sits relative to Openplanet's (whichever was installed later runs first). The order is
  not guaranteed, and G7 records what was observed.
- Both save and restore the full context state around their passes, so neither sees the other's state.
- `Status` warns when EppLines or EppFxDev is loaded.
- **World layer.** Draw3D only reads the game's scene depth, at Present, through its own view; EppLines'
  hooks and Draw3D's view never share a binding. EppLines' scene-pass meshes depth-test against EppLines'
  own copy of the depth and are drawn into the scene colour before post-processing. They therefore appear
  in the game's image under Draw3D's marks but do **not** hide world-layer marks, because they never reach
  the game's depth buffer. G7 is re-run with a `world` scene (G10).
- **Gate G7** covers both load orders, both unload orders, and EppLines' own native retirement while
  Draw3D is bound, with 5 minutes of play after each step: no crash, no state leak (G2 sentinels), and
  both sets of marks visible.

## Reload matrix

| Action | Expected |
|---|---|
| Reload this plugin, same DLL | Scenes are gone; registration returns; the same pinned image is bound again with the full checks; drawing resumes on the first new scene. |
| Reload this plugin with a new DLL build | The new image's `D3_Bind` releases the old binding (if still held) and binds. The old image stays mapped and idle. |
| Swapchain or device recreated (for example a fullscreen toggle) | `D3_Detach`, then a bind to the new pointers after the stability window. |
| Render scale or resolution changed | The scene-depth pointer read in `Render()` changes; `D3_SetSceneDepth` replaces the cached view on that frame (`sceneDepthChanges` steps). World scenes keep drawing if the new size is in band, else they are skipped with `out_of_band`. |
| Device lost | The image releases everything and is idle; `vector` with `device_lost`; a bind after the pointers settle, or on `Status {rebind:true}`. |
| Old script generation died without `OnDisabled` | The next generation's start-up `D3_ReleaseAll` releases the leftover binding, even if the new generation then stays in `vector`. |
| Reload tm-control-mcp (managed) | This plugin unloads and is restored; scenes are gone; registration returns once this plugin has loaded. |
| Disable this plugin | Marks disappear by the next frame (binding released); the pack is unregistered; the idle image stays mapped. |
| Consumer plugin unloads | Its scenes are removed within 1 s. |
| Game update with an unknown build | `vector` mode with `unsupported_build`; no private reads; MCP and exports keep working. |
