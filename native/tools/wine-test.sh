#!/usr/bin/env bash
# Run in a private filesystem /tmp, display, IPC/network namespace and session
# bus. In particular, never use the system Wine prefix or the live game prefix.
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"
mkdir -p build/{wine-home,wine-prefix}
private=$(mktemp -d "$root/build/wine-run.XXXXXXXX")
trap 'rm -rf -- "$private"' EXIT
mkdir -m 700 "$private/runtime"
bwrap --die-with-parent --unshare-ipc --unshare-net --ro-bind / / \
    --dev /dev --tmpfs /dev/shm --proc /proc \
    --tmpfs "/run/user/$(id -u)" --bind "$root/build" "$root/build" --bind "$private" /tmp --tmpfs /tmp/.X11-unix --chdir "$root" \
    --unsetenv DISPLAY --unsetenv XAUTHORITY --unsetenv DBUS_SESSION_BUS_ADDRESS \
    --unsetenv WINELOADER --unsetenv WINESERVER \
    --setenv WAYLAND_DISPLAY draw3d-no-wayland --setenv XDG_RUNTIME_DIR /tmp/runtime \
    --setenv HOME "$root/build/wine-home" --setenv WINEPREFIX "$root/build/wine-prefix" \
    --setenv TMPDIR /tmp --setenv MESA_SHADER_CACHE_DISABLE true --setenv LIBGL_ALWAYS_SOFTWARE 1 \
    --setenv WINEDEBUG "${WINEDEBUG:--all}" --setenv WINEDLLOVERRIDES "winemenubuilder.exe=d${DRAW3D_WINE_OVERRIDES:+;$DRAW3D_WINE_OVERRIDES}" \
    dbus-run-session -- bash -euo pipefail -c '
        # -displayfd chooses a free display in this namespace without touching :0.
        Xvfb -screen 0 640x480x24 -nolisten tcp -displayfd 3 3>/tmp/display 2>/tmp/xvfb.log &
        xpid=$!
        cleanup() {
            local server
            server=$(command -v wineserver || true)
            if [[ ! $server && -x /usr/lib/x86_64-linux-gnu/wine/wineserver ]]; then
                server=/usr/lib/x86_64-linux-gnu/wine/wineserver
            fi
            if [[ $server ]]; then
                "$server" -k 2>/dev/null || true
                timeout 5s "$server" -w || true
            fi
            kill "$xpid" 2>/dev/null || true
            wait "$xpid" || true
        }
        trap cleanup EXIT
        for _ in {1..100}; do
            [[ -s /tmp/display ]] && break
            kill -0 "$xpid" || { grep . /tmp/xvfb.log >&2; exit 1; }
            sleep 0.05
        done
        read -r number </tmp/display
        export DISPLAY=:$number
        /usr/bin/timeout --kill-after=5s 120s /usr/bin/wine "$@"
    ' draw3d-wine "$@"
