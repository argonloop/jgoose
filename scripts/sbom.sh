#!/bin/sh
# Writes a CycloneDX 1.5 SBOM (JSON) for one release binary to stdout.
# Usage: scripts/sbom.sh <jgoose version> <target name> < components
# Each input line is "<name> <version>": a library or tool whose code is linked into that binary.
set -eu
[ $# -eq 2 ] || { echo "usage: scripts/sbom.sh <version> <target> < components" >&2; exit 2; }
esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
printf '{"bomFormat":"CycloneDX","specVersion":"1.5","version":1,\n'
printf ' "metadata":{"component":{"type":"application","name":"jgoose","version":"%s","description":"%s"}},\n' "$(esc "$1")" "$(esc "$2")"
printf ' "components":['
sep=
while read -r name ver; do
    [ -n "$name" ] || continue
    printf '%s\n  {"type":"library","name":"%s","version":"%s"}' "$sep" "$(esc "$name")" "$(esc "${ver:-unknown}")"
    sep=,
done
printf '\n ]}\n'
