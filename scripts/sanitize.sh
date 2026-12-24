#!/usr/bin/env bash
# Runs the test suite with jgoose, native/shim.h and the Goose runtime built under AddressSanitizer and
# UndefinedBehaviorSanitizer: a read or write outside a buffer, a use after free or undefined arithmetic stops the
# test that hit it. Needs clang. Usage: scripts/sanitize.sh [name_filter]     (same filter as scripts/test.sh)
# The sanitized ./jgoose is replaced by a normal build at the end.
set -u
cd "$(dirname "$0")/.."
cc=${SANITIZE_CC:-$(command -v clang)}
[ -n "$cc" ] || { echo "scripts/sanitize.sh: clang not found (set SANITIZE_CC)" >&2; exit 2; }
san=$PWD/build/san
mkdir -p "$san"
# goose build takes a compiler, not compiler flags: the flags go into a wrapper named like the compiler
cat > "$san/clang" <<WRAP
#!/bin/sh
exec "$cc" -fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer -g "\$@"
WRAP
chmod +x "$san/clang"
export GOOSE_CC="$san/clang"
export GOOSE_HOME="$san/goose-home"      # its own cache: objects built with and without the sanitizers do not mix
# leaks are not checked: jgoose is a short-lived process that frees at exit. Everything else aborts with a report.
export ASAN_OPTIONS="detect_leaks=0:abort_on_error=1:${ASAN_OPTIONS:-}"
export UBSAN_OPTIONS="print_stacktrace=1:halt_on_error=1:${UBSAN_OPTIONS:-}"
export FUZZ_N="${FUZZ_N:-20000}"
scripts/test.sh "$@"; rc=$?
reports=$(grep -lE 'ERROR: AddressSanitizer|runtime error:' build/test-logs/*.out 2>/dev/null)
if [ -n "$reports" ]; then echo "sanitizer reports in:"; echo "$reports" | sed 's/^/  /'; rc=1; fi
unset GOOSE_CC GOOSE_HOME
if ! goose build jgoose.goose > build/test-logs/jgoose.build 2>&1; then
    echo "scripts/sanitize.sh: the normal build of jgoose failed, see build/test-logs/jgoose.build" >&2
    [ "$rc" != 0 ] || rc=1
fi
exit $rc
