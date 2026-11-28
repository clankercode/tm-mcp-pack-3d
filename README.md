# TM MCP Pack 3D (Draw3D)

An Openplanet plugin for Trackmania 2020 that gives agents and other plugins temporary 3D marks (boxes, spheres, rings, routes, callouts), through `tm-control-mcp` tools and plugin exports. Version `0.2.0` is ApiVersion 2. Every scene has a required `layer`:
- `world` marks are hidden behind game geometry, using the game's own depth buffer.
- `overlay` marks draw through everything.

Marks draw natively through a bundled D3D11 DLL, or with a vector fallback. Consumers of ApiVersion 1 should read `docs/spec/consumer-migration-r77.md`.

## Local development

Requires Openplanet with `tm-control-mcp`, `Camera`, and `VehicleState`, plus [`openplanet-lsp`](https://github.com/clankercode/lsp-openplanet), `rsync`, and Python 3 on the host. `release-check` also requires `zip`.

```sh
./build.sh dev               # stage, check, and reload through tm-control-mcp
./tools/run-plugin-tests.sh  # reload again and verify a fresh DEV suite
./build.sh release-check     # stage a non-DEV copy and make a local .op archive; no reload
./build.sh native           # native lane entrypoint; no native sources in this scaffold
```

`OPENPLANET_DIR` overrides the default Proton data directory (`~/.steam/debian-installation/steamapps/compatdata/2225070/pfx/drive_c/users/steamuser/OpenplanetNext`). DEV reloads use the local bridge at `127.0.0.1` on `TM_MCP_PORT` (default `30006`) and refuse to load if the staged folder is not the running game's. Release-check stages to the same directory unless overridden; use a separate data folder for release-check when keeping DEV bytes on disk matters.

Run `python3 -B -m unittest discover -s tools -p test_build_tools.py -v` for host-only staging and reload fixtures.

See [the packaging and lifecycle spec](docs/spec/07-packaging-lifecycle.md) and [the progress log](docs/progress.md). Dual-licensed: [UNLICENSE](UNLICENSE) (public domain) or [CC0 1.0](LICENSE-CC0) — choose either. Both cover the AngelScript plugin and the native DLL sources; [native/PROVENANCE.md](native/PROVENANCE.md) records what the native lane adapted from `epp-3d@68a60a9`.
