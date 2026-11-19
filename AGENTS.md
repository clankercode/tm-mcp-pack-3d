# Draw3D development

- Read the [spec](docs/spec/) and the parent Openplanet workspace instructions. `src/` is canonical and stages flat into `Plugins/tm-mcp-pack-3d/`; never edit staged scripts. The module and exports namespace are `Draw3D`.
- Default to the running game's Proton `OpenplanetNext`, not the stale `~/OpenplanetNext`. Use `OPENPLANET_DIR` to override; never switch targets or restart the game to get a passing reload.
- Run `openplanet-lsp check` before and after AngelScript edits (include `-D DEV` on source when editing DEV tests). `./build.sh dev` checks the staged bytes and requires a fresh successful load. Use `tools/run-plugin-tests.sh` for fresh self-checks.
- Keep deterministic `[Test]` bodies in neighboring `*_Test.as` files; register them in `src/TestKit.as`. Tests must not dereference the context (the DEV runner passes null). Throw on failures.
- Keep `docs/progress.md` append-only; record actual evidence, not expected output. Commit locally and do not push. Max owns version numbers.
- Do not depend on `tm-epp-lines` or `epp-3d`. Track any future code copied from `epp-3d@68a60a9` in `native/PROVENANCE.md`.
