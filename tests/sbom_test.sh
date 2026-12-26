#!/usr/bin/env bash
# scripts/sbom.sh: the list of linked libraries becomes a CycloneDX file that parses.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; echo "  got: $3"; fails=$((fails+1)); fi; }
out=$(printf 'openssl 3.5.10\ncurl 8.24.0\n\nodd"name 1\\2\nnover\n' | sh "$root/scripts/sbom.sh" 9.9.9 linux-x86_64); rc=$?
f() { printf '%s' "$out" | python3 "$root/tests/fixtures/json_field.py" "$1"; }
[ $rc = 0 ] && [ "$(f bomFormat)" = CycloneDX ] && [ "$(f specVersion)" = 1.5 ]; check $? "the SBOM is CycloneDX JSON" "rc=$rc $out"
c=$(f components)
case "$c" in *'"name": "openssl", "version": "3.5.10"'*'"name": "curl", "version": "8.24.0"'*) r=0;; *) r=1;; esac; check $r "it lists each library with its version" "$c"
case "$c" in *'odd\"name'*'1\\2'*'"name": "nover", "version": "unknown"'*) r=0;; *) r=1;; esac; check $r "odd characters are escaped and a missing version is unknown" "$c"
case "$(f metadata)" in *'"name": "jgoose", "version": "9.9.9"'*linux-x86_64*) r=0;; *) r=1;; esac; check $r "it names the jgoose version and the target" "$(f metadata)"
sh "$root/scripts/sbom.sh" only-one </dev/null >/dev/null 2>&1; [ $? = 2 ]; check $? "wrong arguments are refused" ""
out=$(sh "$root/scripts/sbom.sh" 1 t </dev/null); [ "$(printf '%s' "$out" | python3 "$root/tests/fixtures/json_field.py" components)" = "[]" ]; check $? "no components is still valid JSON" "$out"
# every action in the workflows is pinned to a full commit id
bad=$(grep -hE '^\s*-?\s*uses:' "$root"/.github/workflows/*.yml | grep -v 'uses: \./' | grep -vE '@[0-9a-f]{40}( |$)')
[ -z "$bad" ]; check $? "every GitHub Action is pinned to a commit id" "$bad"
[ $fails = 0 ]
