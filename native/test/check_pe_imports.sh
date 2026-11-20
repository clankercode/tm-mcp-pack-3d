#!/usr/bin/env bash
# Build a real PE with an intentionally forbidden CRT API-set import. It is
# inspected, never loaded: FixtureImport need not be a real OS export.
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
mkdir -p "$root/build"
scratch=$(mktemp -d "$root/build/pe-import-fixture.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
printf 'LIBRARY api-ms-win-crt-runtime-l1-1-0.dll\nEXPORTS\n  FixtureImport\n' > imported.def
printf 'Probe\n' > exports.oracle
x86_64-w64-mingw32-dlltool -d imported.def -l libfixture.a
printf '__declspec(dllimport) void FixtureImport(void);\n__declspec(dllexport) void Probe(void) { FixtureImport(); }\n' |
    TMPDIR="$scratch" x86_64-w64-mingw32-gcc -shared -x c - -x none libfixture.a -o fixture.dll
if output=$(bash "$root/tools/check-pe.sh" fixture.dll exports.oracle 2>&1); then
    printf '%s\nFAIL: PE check accepted a forbidden CRT API-set import\n' "$output" >&2
    exit 1
fi
if [[ $output != *'Unexpected DLL dependency: api-ms-win-crt-runtime-l1-1-0.dll'* ]]; then
    printf '%s\nFAIL: PE check failed for another reason\n' "$output" >&2
    exit 1
fi
printf 'forbidden CRT API-set import rejected: PASS\n'
