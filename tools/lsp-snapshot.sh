#!/usr/bin/env bash
# LSP check of the current src/ in DEV and release form, on snapshot copies (never from the repo root:
# native/build's wine prefix maps z: to / and hangs the checker). Uses the lease's typedb when OPENPLANET_DIR
# is set, else ~/OpenplanetNext. Exit status: non-zero if either profile reports an error.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
op_dir="${OPENPLANET_DIR:-$HOME/OpenplanetNext}"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
rc=0
for profile in dev release; do
    dest="$tmp/$profile/tm-mcp-pack-3d"
    mkdir -p "$dest"
    rsync -a "$root/src/" "$dest/"
    if [[ $profile == dev ]]; then
        sed -e 's/^#__DEFINES__$/defines = ["DEV"]/' "$root/info.toml" > "$dest/info.toml"
    else
        sed '/^#__DEFINES__$/d' "$root/info.toml" > "$dest/info.toml"
    fi
    printf '== %s ==\n' "$profile"
    openplanet-lsp check --typedb-dir "$op_dir" --plugins-dir "$op_dir/Plugins" --plugins-dir "$root/.." "$dest" || rc=1
done
exit $rc
