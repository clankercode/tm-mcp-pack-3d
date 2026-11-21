#!/usr/bin/env bash
set -euo pipefail

mode="${1:-dev}"
case "$mode" in
    dev|release-check|native) ;;
    *) printf 'usage: ./build.sh [dev|release-check|native]\n' >&2; exit 2 ;;
esac

root="$(cd "$(dirname "$0")" && pwd)"
slug=tm-mcp-pack-3d
# dev stages AND reloads, so it needs an explicit target (fail closed); release-check keeps the primary default.
if [[ "$mode" == dev && ( -z "${OPENPLANET_DIR:-}" || -z "${TM_MCP_PORT:-}" ) ]]; then
    printf 'build.sh dev: set OPENPLANET_DIR and TM_MCP_PORT explicitly (no primary default).\n' >&2
    exit 2
fi
op_dir="${OPENPLANET_DIR:-/home/xertrov/.steam/debian-installation/steamapps/compatdata/2225070/pfx/drive_c/users/steamuser/OpenplanetNext}"
plugins_dir="$op_dir/Plugins"
dest="$plugins_dir/$slug"

# The DLL is rebuilt unless the state file records these exact inputs AND the DLL they produced, and that DLL is
# still current with matching content. CMAKE_BUILD_TYPE is pinned in the justfile; test/render/out is output.
build_native() {
    local state="$root/native/build/draw3d-inputs.sha256" hash dist="$root/native/dist" cur
    hash="$(cd "$root/native" && find . \( -path ./build -o -path ./dist -o -path ./test/render/out \) -prune \
        -o -type f -print0 | sort -z | xargs -0r sha256sum | sha256sum | cut -d' ' -f1)"
    cur="$( [[ -f "$dist/current.txt" ]] && cat "$dist/current.txt" || true)"
    if [[ -f "$state" && $(<"$state") == "$hash $cur" && "$cur" =~ ^draw3d_[0-9a-f]{4}_([0-9a-f]{8})\.dll$ \
          && -f "$dist/$cur" && $(sha256sum < "$dist/$cur") == "${BASH_REMATCH[1]}"* ]]; then
        return
    fi
    # The native justfile builds the DLL into native/dist (content-addressed name + current.txt) and runs every
    # gate (unit, lifecheck, loadcheck, oracle, render) under the isolated Wine; CMake defines no ctest tests.
    just --justfile "$root/native/justfile" native-all
    compgen -G "$root/native/dist/draw3d_*.dll" >/dev/null || {
        printf 'Native build did not produce a Draw3D DLL in native/dist/\n' >&2; return 1;
    }
    printf '%s %s\n' "$hash" "$(<"$dist/current.txt")" > "$state"
}

if [[ -f "$root/native/CMakeLists.txt" ]]; then
    build_native
    if [[ "$mode" == dev ]]; then
        # T18 (spec 09 § Gating): a DEV staging carries the DEV DLL (D3_DebugTexture exists only there).
        # native-build-dev is its own incremental build with its own content-addressed name.
        just --justfile "$root/native/justfile" native-build-dev
        [[ -f "$root/native/dist/dev-current.txt" ]] || {
            printf 'DEV build did not produce native/dist/dev-current.txt\n' >&2; exit 1;
        }
    fi
elif [[ "$mode" == native ]]; then
    printf 'Native build is not available yet (no native/CMakeLists.txt).\n' >&2
    exit 1
fi
[[ "$mode" != native ]] || exit 0

# M6: say where this run stages, before it stages — a mistaken run is visible in the transcript
# (the misstage incident, T13). dev already refuses to run without an explicit OPENPLANET_DIR.
if [[ -n "${OPENPLANET_DIR:-}" ]]; then
    printf 'Staging into: %s (OPENPLANET_DIR)\n' "$op_dir"
else
    printf 'Staging into: %s (primary default)\n' "$op_dir"
fi

[[ -d "$plugins_dir" ]] || { printf 'Missing Plugins directory: %s\n' "$plugins_dir" >&2; exit 1; }
[[ ! -L "$dest" ]] || { printf 'Refusing to stage into a symlink: %s\n' "$dest" >&2; exit 1; }
mkdir -p "$dest"
rsync -a --delete --filter='P /bin/' --exclude='/bin/' "$root/src/" "$dest/"

manifest() {
    if [[ "$mode" == dev ]]; then
        sed -e 's/^#__DEFINES__$/defines = ["DEV"]/' -e 's/^name = "\(.*\)"$/name = "\1 (Dev)"/' "$root/info.toml"
    else
        sed '/^#__DEFINES__$/d' "$root/info.toml"
    fi
}
manifest > "$dest/info.toml"

shopt -s nullglob
artifacts=("$root/native/dist/"draw3d_*.dll)
dll=""
if (( ${#artifacts[@]} == 0 )); then
    printf 'No native/dist Draw3D DLL yet; skipping DLL copy.\n'
else
    if [[ -f "$root/native/dist/current.txt" ]]; then
        dll="$(<"$root/native/dist/current.txt")"
    elif (( ${#artifacts[@]} == 1 )); then
        dll="${artifacts[0]##*/}"
    fi
    if [[ "$mode" == dev && -f "$root/native/dist/dev-current.txt" ]]; then
        dll="$(<"$root/native/dist/dev-current.txt")"  # T18: the DEV staging carries the DEV DLL
    fi
    [[ "$dll" =~ ^draw3d_[0-9a-f]{4}_([0-9a-f]{8})\.dll$ ]] || {
        printf 'Cannot identify the current content-addressed Draw3D DLL (check native/dist/current.txt).\n' >&2; exit 1;
    }
    hash8="${BASH_REMATCH[1]}"
    hash="$(sha256sum < "$root/native/dist/$dll")"
    [[ "$hash" == "$hash8"* ]] || { printf 'DLL hash does not match its name: %s\n' "$dll" >&2; exit 1; }
    [[ ! -L "$dest/bin" ]] || { printf 'Refusing to stage DLLs into a symlink.\n' >&2; exit 1; }
    mkdir -p "$dest/bin"
    # Never overwrite a content-addressed DLL; another running game may have it pinned.
    cp --update=none "$root/native/dist/$dll" "$dest/bin/$dll"
    [[ $(sha256sum < "$dest/bin/$dll") == "$hash" ]] || {
        printf 'Staged DLL differs from the artifact: %s\n' "$dll" >&2; exit 1;
    }
    printf '%s\n' "$dll" > "$dest/bin/current.txt.tmp"
    mv -f "$dest/bin/current.txt.tmp" "$dest/bin/current.txt"
    python3 -B "$root/tools/prune-dlls.py" "$dest/bin" "$dll"
fi

diff -qr --exclude=bin --exclude=info.toml "$root/src/" "$dest/"
manifest | cmp - "$dest/info.toml"
printf 'Staging diff: clean (source and generated manifest): %s\n' "$dest"
openplanet-lsp check --typedb-dir "$op_dir" --plugins-dir "$plugins_dir" --plugins-dir "$root/.." "$dest"

if [[ "$mode" == dev ]]; then
    python3 -B "$root/tools/reload-plugin.py" "$dest"
else
    # Archive from staging, not source, but never include old pinned images.
    archive="$root/$slug.op"
    package="$(mktemp -d "$root/.superpowers-package.XXXXXX")"
    trap 'rm -rf -- "$package"' EXIT
    rsync -a --exclude='/bin/' "$dest/" "$package/"
    if [[ -n "$dll" ]]; then
        mkdir "$package/bin"
        cp "$dest/bin/$dll" "$dest/bin/current.txt" "$package/bin/"
    fi
    (cd "$package" && zip -qr "$package/$slug.op" .)
    mv -f "$package/$slug.op" "$archive"
    printf 'Release check archive: %s\n' "$archive"
fi
