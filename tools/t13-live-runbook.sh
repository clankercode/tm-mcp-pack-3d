#!/usr/bin/env bash
# T13 live round, run top to bottom against ONE leased instance. Every step logs to $out and stops on failure.
# Usage: TM_MCP_PORT=<lease port> OPENPLANET_DIR=<lease OpenplanetNext> tools/t13-live-runbook.sh [step...]
# Steps: preflight stage suite pytest native capture (default: all, in that order). The Present note and the
# report are sent by hand after this exits 0 (see the T13 report's "Live runbook").
# On a crash (bridge gone, "Crash in" window): stop, keep $out, capture LogCrash + log tail, report.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
: "${TM_MCP_PORT:?set TM_MCP_PORT to the lease port}"
: "${OPENPLANET_DIR:?set OPENPLANET_DIR to the lease OpenplanetNext}"
case "$TM_MCP_PORT" in 30006|30900|31000) echo "refusing forbidden port $TM_MCP_PORT" >&2; exit 2 ;; esac
[[ "$OPENPLANET_DIR" != */compatdata/2225070/* && "$OPENPLANET_DIR" != */compatdata-9/* \
   && "$OPENPLANET_DIR" != */compatdata-10/* ]] || { echo "refusing non-lease OPENPLANET_DIR" >&2; exit 2; }
export TM_MCP_PORT OPENPLANET_DIR
log="$OPENPLANET_DIR/Openplanet.log"
out="$root/.superpowers/sdd/2026-11-19-draw3d-pack/evidence/t13-live"
mkdir -p "$out"
call() { python3 -B "$root/../tm-control-mcp/tools/call.py" --skip-process-check --port "$TM_MCP_PORT" "$@"; }
ready() { call GetReadiness "{\"want\":\"$1\"}" | python3 -c \
    'import json,sys; r=json.load(sys.stdin); sys.exit(0 if r.get("ok") and r["data"]["result"]["output"].get("ready") else 1)'; }
mode() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["data"]["result"]["output"]["renderer"]["mode"])' "$1"; }
say() { printf '\n== %s %s\n' "$(date +%T)" "$*" | tee -a "$out/run.txt"; }

preflight() {
    say "preflight: readiness, HEAD, staged-source identity"
    call GetReadiness '{"want":"any"}' | tee "$out/readiness.json" | python3 -c \
        'import json,sys; r=json.load(sys.stdin); sys.exit(0 if r.get("ok") else 1)'
    git -C "$root" log --oneline -1 | tee -a "$out/run.txt"
    [[ -z $(git -C "$root" status --porcelain -- src info.toml native) ]] || { echo "dirty tree" >&2; exit 1; }
    cat "$root/native/dist/current.txt" | tee -a "$out/run.txt"
}

# build.sh dev (staging diff, staged-tree LSP, reload) + fresh-log SELFCHECK SUITE "<n> passed, 0 failed".
stage_and_suite() {
    say "stage + reload + DEV suite (expects 195 passed, 0 failed)"
    bash "$root/tools/run-plugin-tests.sh" 2>&1 | tee "$out/suite.txt"
    grep -E "Draw3D: (loaded|released)|Draw3D.*(error|failed)" "$log" | tail -5 | tee -a "$out/run.txt" || true
}

live_pytest() {
    say "pytest tests/live (parity, lifecycle, tools, validation)"
    # A 'game not available' skip means the bridge was down: treat it as a failure, not a pass.
    python3 -m pytest "$root/tests/live" -q -rs 2>&1 | tee "$out/pytest.txt"
    ! grep -q "game not available" "$out/pytest.txt" || { echo "live tests skipped: bridge down" >&2; exit 1; }
}

native_status() {
    say "editor + Status mode native"
    ready editor || { call EditNewMap '{"vista":"stadium155-day"}' | tee -a "$out/run.txt"; }
    for _ in $(seq 1 60); do ready editor && break; sleep 1; done
    ready editor || { echo "editor never became ready" >&2; exit 1; }
    call Draw3D.Status '{"rebind":true}' > /dev/null
    for _ in $(seq 1 20); do
        call Draw3D.Status '{}' > "$out/status.json"
        [[ $(mode "$out/status.json") == native ]] && break; sleep 1
    done
    [[ $(mode "$out/status.json") == native ]] || { echo "Status never reached mode native" >&2; cat "$out/status.json"; exit 1; }
}

capture() {
    say "canonical capture: Demo tour (native marks + NanoVG callout)"
    call Draw3D.Demo '{"name":"tour","scene":"t13-canonical"}' | tee "$out/demo.json"
    sleep 2
    call Draw3D.Status '{}' > "$out/status-capture.json"
    # Window grab: an engine TakeScreenshot does not include Draw3D's composite or overlays (T13 live round 1).
    local gp wid n
    n=$(sed -n 's#.*/compatdata-\([0-9]*\)/.*#\1#p' <<< "$OPENPLANET_DIR")
    gp=$(pgrep -f 'Z:.*Trackmania.exe' | while read -r p; do tr '\0' '\n' < "/proc/$p/environ" 2>/dev/null \
        | grep -qx "TM_INSTANCE=$n" && echo "$p" || true; done | head -1)
    wid=$(for w in $(xdotool search --pid "$gp" 2>/dev/null); do
        xdotool getwindowgeometry "$w" | grep -q 'Geometry: 1x1' || { echo "$w"; break; }; done || true)
    [[ -n "$wid" ]] || { echo "no Trackmania window for the lease" >&2; exit 1; }
    import -window "$wid" "$out/canonical-native.png"
    echo "window grab: $out/canonical-native.png (pid $gp, wid $wid)" | tee -a "$out/run.txt"
    call Draw3D.CloseScene '{"scene":"t13-canonical"}' | tee -a "$out/run.txt"
}

steps=("$@"); (( ${#steps[@]} )) || steps=(preflight stage suite pytest native capture)
for s in "${steps[@]}"; do
    case "$s" in
        preflight) preflight ;;
        stage|suite) [[ ${done_suite:-} ]] || { stage_and_suite; done_suite=1; } ;;
        pytest) live_pytest ;;
        native) native_status ;;
        capture) capture ;;
        *) echo "unknown step $s" >&2; exit 2 ;;
    esac
done
say "all steps passed; evidence in $out"
