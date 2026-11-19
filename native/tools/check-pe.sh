#!/usr/bin/env bash
set -euo pipefail
pe=$(x86_64-w64-mingw32-objdump -p "$1")
# Never filter by name prefix: unexpected non-D3_ exports must fail too.
actual=$(printf '%s\n' "$pe" | perl -ne '
    $names = 1, next if /\[Ordinal\/Name Pointer\] Table/;
    $names = 0 if $names && /^\s*$/;
    print "$1\n" if $names && /^\s*\[\s*\d+\]\s+(?:\+base\[\s*\d+\]\s+[[:xdigit:]]+\s+)?(\S+)\s*$/;
' | LC_ALL=C sort)
diff -u "$2" <(printf '%s\n' "$actual")
# The address table count also detects accidental ordinal-only exports.
expected_count=$(wc -l < "$2")
addresses=$(printf '%s\n' "$pe" | perl -ne '
    $counts = 1 if /^Number in:/;
    $counts = 0 if /^Table Addresses/;
    print $1 if $counts && /^\s*Export Address Table\s+([[:xdigit:]]+)\s*$/;
')
if [[ ! "$addresses" =~ ^[0-9a-fA-F]+$ ]] || (( 16#$addresses != expected_count )); then
    printf 'Unexpected number of export address entries: %s\n' "$addresses" >&2
    exit 1
fi
printf 'Export oracle: %s names match\n' "$(printf '%s\n' "$actual" | wc -l)"
imports=$(printf '%s\n' "$pe" | perl -ne 'print "$1\n" if /^\s*DLL Name: (\S+)/' | LC_ALL=C sort -u)
printf 'PE imports:\n%s\n' "$imports"
[[ -n "$imports" ]]
while read -r dll; do
    case "${dll,,}" in
        kernel32.dll|msvcrt.dll) ;;
        api-ms-win-crt-*.dll) printf 'Toolchain CRT import: %s\n' "$dll" ;;
        *) printf 'Unexpected DLL dependency: %s\n' "$dll" >&2; exit 1 ;;
    esac
done <<< "$imports"
