# TM MCP Pack 3D (Draw3D)

An Openplanet plugin for Trackmania 2020, intended to give agents temporary 3D marks through `tm-control-mcp`. The current `0.1.0` scaffold starts in vector mode but does not draw or register tools yet.

## Local development

Requires Openplanet with `tm-control-mcp`, `Camera`, and `VehicleState`, plus `openplanet-lsp`, `rsync`, and Python 3 on the host. `release-check` also requires `zip`.

```sh
./build.sh dev               # stage, check, and reload through tm-control-mcp
./tools/run-plugin-tests.sh  # reload again and verify a fresh DEV suite
./build.sh release-check     # stage a non-DEV copy and make a local .op archive; no reload
./build.sh native           # native lane entrypoint; no native sources in this scaffold
```

`OPENPLANET_DIR` overrides the default Proton data directory (`~/.steam/debian-installation/steamapps/compatdata/2225070/pfx/drive_c/users/steamuser/OpenplanetNext`). DEV reloads use the local bridge at `127.0.0.1` on `TM_MCP_PORT` (default `30006`) and refuse to load if the staged folder is not the running game's. Release-check stages to the same directory unless overridden; use a separate data folder for release-check when keeping DEV bytes on disk matters.

Run `python3 -B -m unittest discover -s tools -p test_build_tools.py -v` for host-only staging and reload fixtures.

See [the packaging and lifecycle spec](docs/spec/07-packaging-lifecycle.md) and [the progress log](docs/progress.md). The Unlicense applies to the first-party AngelScript scaffold; any later native code has separate provenance and licensing.
