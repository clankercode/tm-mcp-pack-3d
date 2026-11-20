#!/usr/bin/env bash
# Adapted from tm-mcp-pack-visual/tools/run-plugin-tests.sh.
# Reload a DEV generation and check only SELFCHECK lines it adds to the log.
set -euo pipefail

# Usage: tools/run-plugin-tests.sh --count   (registry check only; stages nothing)
#        OPENPLANET_DIR=<lease> TM_MCP_PORT=<port> tools/run-plugin-tests.sh   (stage, reload, check the suite)
root="$(cd "$(dirname "$0")/.." && pwd)"
count_only=0
[[ "${1:-}" != --count ]] || count_only=1
suite=tm-mcp-pack-3d

# Compare multisets so omitted, stale, or duplicated registrations fail.
declared="$(find "$root/src" -name '*_Test.as' -exec grep -A1 -hE '^[[:space:]]*\[Test\]' {} + \
    | { grep -oP 'void\s+\K\w+' || [[ $? == 1 ]]; } | sort)"
registered="$({ grep -oP '^\s*Reg\("\K\w+' "$root/src/TestKit.as" || [[ $? == 1 ]]; } | sort)"
if [[ -z "$declared" || "$declared" != "$registered" || -n $(uniq -d <<< "$declared") ]]; then
    printf 'src/TestKit.as registry is out of sync with the [Test] functions:\n' >&2
    diff -u --label declared --label registered <(printf '%s\n' "$declared") <(printf '%s\n' "$registered") >&2 || true
    exit 1
fi
count="$(grep -c . <<< "$declared")"
printf 'registry: %s [Test] functions, all registered\n' "$count"
(( count_only == 0 )) || exit 0

# Fail closed: staging and reload need an explicit lease; there is no default (the user's primary) prefix.
[[ -n "${OPENPLANET_DIR:-}" && -n "${TM_MCP_PORT:-}" ]] || {
    printf 'Refusing to stage: set OPENPLANET_DIR and TM_MCP_PORT explicitly (or use --count).\n' >&2; exit 2;
}
op_dir="$OPENPLANET_DIR"
log="$op_dir/Openplanet.log"
[[ -r "$log" ]] || { printf 'No readable Openplanet log at %s (set OPENPLANET_DIR).\n' "$log" >&2; exit 1; }
read -r identity before < <(stat -Lc '%d:%i %s' "$log")
"$root/build.sh" dev

for ((i = 0; i < 40; i++)); do
    read -r current after < <(stat -Lc '%d:%i %s' "$log")
    if [[ "$identity" != "$current" ]] || (( after < before )); then
        printf 'Openplanet.log rotated or truncated during self checks.\n' >&2; exit 1
    fi
    results="$(tail -c +"$((before + 1))" "$log" | grep -F "[$suite]" | grep -F 'SELFCHECK ' || true)"
    summary="$(grep -F "SELFCHECK SUITE: $suite," <<< "$results" || true)"
    [[ -z "$summary" ]] || break
    sleep 0.5
done
printf '%s\n' "$results" | sed -n 's/.*\]  \(SELFCHECK .*\)\r\?$/\1/p'
expected="SELFCHECK SUITE: $suite, $count passed, 0 failed"
if [[ "${summary//$'\r'/}" != *"[$suite]  $expected" ]]; then
    printf 'Expected one fresh successful in-game suite with %s tests.\n' "$count" >&2
    exit 1
fi
# A repeated suite would make attribution ambiguous even if its last run passed.
[[ "$summary" != *$'\n'* ]] || { printf 'Found multiple suites in the fresh log window.\n' >&2; exit 1; }
