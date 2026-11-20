# Draw3D pack: specification

Status: draft for review, 2026-11-19. This spec implements the [brief](../brief/README.md). Where the brief
and the spec disagree, the spec wins. Where the spec and the code disagree, fix one of them; never leave
both.

Reference revisions read while writing it (source only; nothing was built or run): `epp-3d` `68a60a9`,
`tm-epp-lines` `b618cbe`, `tm-control-mcp` `34d5d4f`, `tm-mcp-pack-visual` `66ec145`. Checker:
`openplanet-lsp 0.8.0`.

## Documents

| # | Document | Contents |
|---|---|---|
| 01 | [architecture.md](01-architecture.md) | Components, ownership, the frame pipeline, and the decisions that shape it. |
| 02 | [renderer.md](02-renderer.md) | Native renderer: binding, draw paths, passes, blending, freshness, state, safety, and the vector fallback. |
| 03 | [native-abi.md](03-native-abi.md) | The C ABI between AngelScript and the DLL, and the frame-packet format. |
| 04 | [scene-model.md](04-scene-model.md) | Scenes, objects, ownership, lifetimes, transactions, error codes, and limits. |
| 05 | [tools.md](05-tools.md) | MCP tools: every input and output, and the object schemas. |
| 06 | [exports.md](06-exports.md) | AngelScript exports and typed builders, and parity with the tools. |
| 07 | [packaging-lifecycle.md](07-packaging-lifecycle.md) | Repository layout, build, staging, DLL loading, the plugin lifecycle, reload, and coexistence. |
| 08 | [validation.md](08-validation.md) | Test layers, runtime gates, the acceptance matrix, performance budgets, and the capture procedure. |
| 09 | [debug-textures.md](09-debug-textures.md) | The DEV-only `Draw3D.DebugTextures` tool: list the viewport's bitmaps, preview one, sample texels (R84). |

## Conventions

- **MUST**, **SHOULD**, and **MAY** have their usual meanings. **Gate** marks something that has to be
  proven at runtime before a dependent feature ships.
- World coordinates are Trackmania metres: Y is up; a block is 32 × 8 × 32 m.
- `px` means **reference pixels**: a length on screen measured against a 1080 px-high viewport.
  `actualPx = px × viewportHeight / 1080`.
- Screen positions in the API are normalised to the game viewport: `[0,0]` is the top-left corner and
  `[1,1]` the bottom-right.
- Colours in the API are sRGB. The renderer converts them (see `02-renderer.md`, *Colour*).
- Versions in `info.toml` are owned by Max. This spec never sets a plugin version. The native ABI has its
  own version number (`03-native-abi.md`), and the request format has its own `schema` number
  (`04-scene-model.md`).

## Decisions at a glance

| Decision | Choice | Why |
|---|---|---|
| API shape | Named **scenes** of **objects**; whole-scene create, then atomic edits by id | One call builds a composition; one call removes it; no half-built state. |
| Entry points | MCP tools and same-named ordinary AngelScript exports, sharing one service | Plugins compose without a socket round trip; one validator. |
| Rendering | Pack-owned DLL draws world geometry; NanoVG draws text and leaders | Real filled volumes; text is easy in NanoVG and hard in D3D. |
| Native pass | End-of-frame pass from `Render()` (which Openplanet runs inside the game's Present) into a **private MSAA overlay target**, composited onto the backbuffer. **No hooks** (kept by R78: the world layer samples the game's scene depth in this pass). Native is used only when its gates have passed ([Draw path](02-renderer.md#draw-path-gate-g0)); otherwise `vector` | Camera-exact during motion; correct overlap between our own objects; avoids pairing the backbuffer with an offscreen depth buffer, which fails under Proton; with no hook there is no hook lifetime, no chain to qualify, and nothing a late caller can reach. |
| Device binding | Private offsets only on a **verified build profile**; structural checks before any COM call | A stale pointer chain or a COM call through a stale pointer crashes the game; an unknown build makes no private read. |
| Frame freshness | Strictly increasing `seq`, one pending slot, one-shot claim per draw opportunity, one empty packet when content ends | Old marks can never stay on screen, even when the script side stalls. |
| Native lifecycle | Images are **pinned** at first bind; detach releases every COM reference; every bind (including after reload) runs the full checks; a per-process in-memory registry lets a new generation or build release a leftover binding at start | Nothing is ever unloaded or unhooked, so no recovery journal is needed. |
| Layers (R77, R78) | Every scene has a **required** `layer`: `world` (hidden behind the game's world by sampling its finished scene depth at Present; native only, otherwise skipped and reported) or `overlay` (always on top, every mode). `Draw3D.SetLayer` changes it. No per-object override. Both layers draw over the game's UI in v1. | **Reverses** v1.0's "x-ray only, `terrain` reserved": Max wants depth-honest marks (R77). Option A keeps the no-hook decision, because it reads the depth at Present instead of hooking the scene pass (R78). A required layer makes every caller choose between honest occlusion and visibility in every mode. Gates G8–G10 prove that the depth is this frame's, in every context, and under motion. |
| Fallback | NanoVG vector renderer when the DLL is unavailable, the build is unknown, or a native gate fails | The pack stays usable across game updates that move private offsets. |
| Published schemas | Loose below the top level; detailed rules enforced by the pack | The Rust MCP adapter validates first; strict nested schemas would hide the pack's precise `code`, `path` and `hint`. |
| Plugin owners | `plugin:<id>` from `Meta::ExecutingPlugin()`, gated by G4; no owner hint | A hint would let one plugin write into another's namespace. |
| Distribution | Local-only folder install with a bundled DLL | Native DLLs cannot ship through the plugin manager. |
