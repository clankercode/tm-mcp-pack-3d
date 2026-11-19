# Plugin initialization brief

This tracked document records the initialization decisions for `tm-mcp-pack-3d`. Machine paths, ports,
and runtime receipts belong in local state that is not tracked (see the validation plan below), not here.
No secrets appear in either.

Status: written with the brief, 2026-11-19, before any code. The *Initialization result* section is
filled in when the first load is proved.

## Simple interview

- **Plugin identity / folder:** id `tm-mcp-pack-3d` (folder `my-plugins/tm-mcp-pack-3d/`), display name
  "TM MCP Pack 3D", module `Draw3D`, MCP pack id `Draw3D`, category `Development`.
- **Purpose:** temporary, presentation-quality 3D marks (boxes, paths, moving spheres, rings, callouts),
  driven by agents over tm-control-mcp and by other plugins through ordinary exports.
- **Existing-plugin discovery:** the bundled catalog helper (`plugin_catalog.py`, public API, broken entries
  included) was searched on 2026-11-19 for `3d`, `draw`, `lines`, `racing line`, `annotation`,
  `trajectory`, `overlay`, and `path`. Plausible overlaps are
  [Racing Line](https://openplanet.dev/plugin/racingline) (draws a leaderboard ghost's line) and
  [Delta Line](https://openplanet.dev/plugin/deltaline) (draws the PB line and a trail). Both draw fixed,
  product-specific lines for players. Neither offers a general primitive API, MCP access, or exports. In
  the local workspace, `tm-epp-lines` and the `epp-3d` DLL are the renderer references. The user
  explicitly requires this pack not to depend on them, so the decision is to **build separately and copy
  code**. `tm-mcp-pack-visual` (camera and capture) and `tm-mcp-pack-presentations` (takes and captions)
  are complementary, not overlapping. Limitation: searching names and descriptions cannot find features
  that a listing doesn't mention.
- **Target games:** Trackmania 2020 (`TMNEXT`) only.
- **Tested games and Openplanet versions/channels:** none yet. The runtime receipt records the exact game
  build and Openplanet version at first load.
- **Publication intent:** **local-only**. A native DLL cannot be distributed through the Openplanet plugin
  manager, and the code will be mostly AI-generated.
- **AI publication constraint:** Openplanet rejects plugins whose code is mostly AI-generated, with no
  exceptions for author experience, prompting, testing, or token spend; tests, human review, and
  disclosure do not establish eligibility. That rules out website and plugin-manager distribution for this
  pack. Any change of intent requires checking the
  [current terms](https://openplanet.dev/docs/plugin-tos) first.
- **Source, provenance, and AI use:** new code, mostly AI-generated in sessions directed by the owner.
  Native code is copied or adapted from the owner's `epp-3d` (at commit `68a60a9`) and AngelScript from
  `tm-epp-lines` (Unlicense, at commit `b618cbe`). The user authorised the copying. `epp-3d` has no tracked
  license file, so `native/PROVENANCE.md` records every copied file with its source path and commit, and
  the owner confirms the license before any redistribution beyond this machine. No third-party code is
  copied in v1: no glTF, OBJ, or image decoders.
- **Paid-feature permissions:** none required. Openplanet `Dev::`/`Import::` access depends on the
  signature mode; the pack reports when it is unavailable (see the spec, `07-packaging-lifecycle.md`).
- **Architecture / module topology:** one plugin module. The bundled DLL is a resource of that plugin,
  not a separate plugin. Ordinary `exports` only, with no `shared_exports`: all cross-plugin data is
  `Json::Value`.
- **Dependencies:** required: `tm-control-mcp` (pack registration), `Camera` (projection), and
  `VehicleState` (car anchor). There are no optional dependencies in v1.
- **Canonical source and build/staging flow:** AngelScript in `src/`; the native DLL source in `native/`,
  built by cross-compiling with MinGW into `native/dist/`. `./build.sh dev` builds the DLL (if needed),
  stages `src/` and the DLL into the live plugin folder, runs `openplanet-lsp check` on the staged bytes,
  and performs a managed reload through tm-control-mcp. The DLL installs no hooks; it draws from
  `Render()`. A script reload detaches from the DLL (releasing every D3D reference) and the next
  generation binds the same pinned image again (spec `03-native-abi.md` § Lifetime rules).
- **Expected Openplanet callbacks:** `Main`, `Update` (scene clock), `Render` (vector
  fallback, callouts, and `D3_DrawNow`, the only native draw path), `RenderInterface` (status window), `RenderMenu`, `OnEnabled`, `OnDisabled`, `OnDestroyed`,
  and one `Meta::RunContext::UpdateSceneEngine` coroutine (frame publish).
- **Smallest observable completion gate:** the plugin loads, logs `Draw3D <version> ready (renderer:
  <mode>)`, and `Draw3D.Status` over MCP returns `{"success":true}` with the renderer mode.
- **Validation plan:** `openplanet-lsp check` against the staged bytes; `diff -qr` between `src/` and the
  staged folder; native unit tests and offscreen render tests under Wine; a fresh `Openplanet.log` window showing
  `Loaded plugin 'tm-mcp-pack-3d'` with no later compile error; and `Draw3D.Status`. Full matrix: spec,
  `08-validation.md`. Local receipts go to `~/.local/state/tm-mcp-pack-3d/` (outside the plugin folder,
  because this folder may not be its own Git checkout).
- **Policy assumptions:** draws only into the local player's own frame; reads no other players' data; no
  network; no input automation; nothing written to maps or replays. Not used to gain a competitive
  advantage. Publication and any licence decision are human-controlled.

## Advanced branches

### Assets

- Fonts: Openplanet's bundled `DroidSans-Bold.ttf`, loaded by name through `nvg::LoadFont`. Nothing new is
  bundled. Native shaders are compiled from source in `native/shaders/`, which is first-party code.

### Dependencies and exports

- Required dependencies: `tm-control-mcp`, `Camera`, and `VehicleState`. Load order: tm-control-mcp before
  this pack. Because the dependency is required, a tm-control-mcp reload unloads this pack too; a managed
  reload restores it, but its scenes are lost (spec, `07-packaging-lifecycle.md`).
- `shared_exports` are not used. The two ordinary export files are `Exports/Draw3D.as` (imports) and
  `Exports/Draw3DBuild.as` (typed builders, compiled into consumers).
- Dependent reload evidence: a fixture consumer plugin (`tests/fixtures/draw3d-consumer/`) proves export
  parity and cleanup when the consumer unloads.

### Build, staging, and defines

- `./build.sh dev|release-check`. `dev` injects `defines = ["DEV"]` and the display-name suffix " (Dev)",
  following `tm-mcp-pack-visual`.
- Exact-bytes check: `diff -qr --exclude=bin --exclude=info.toml` between `src/` and the staged folder,
  the staged `info.toml` against the generated manifest, and `sha256sum` of the staged DLL compared with
  `native/dist/`.

### Authentication and public configuration

- N/A: no secrets, network, or accounts. Settings are UI preferences only (reduced motion, default
  time-to-live, renderer override for debugging).

### Packaging and publication preparation

- Local-only folder install. The release-check profile writes a zip for moving between the owner's
  machines. It is never uploaded.
- No thumbnail and no publication. The AI-use constraint above applies.

## Initialization result

- **Tracked brief path:** `docs/brief/INITIALIZATION-BRIEF.md`.
- **Local state path:** `~/.local/state/tm-mcp-pack-3d/` (not tracked; outside the plugin folder).
- **Manifest and entrypoint:** *pending implementation.*
- **Static diagnostics:** *pending.*
- **First-load evidence:** *pending.*
- **Explicit runtime blocker, if evidence is unavailable:** *pending.*
- **Initialization boundary:** feature work follows the implementation plan derived from `docs/spec/`.
