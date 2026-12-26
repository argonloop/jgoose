#!/usr/bin/env bash
# Build and run every tests/*_test.goose, then tests/*_test.sh (end-to-end against ./jgoose), from the repo root.
# Usage: scripts/test.sh [name_filter]     LIVE=1 also runs tests marked "// live-test" (network, API keys).
# Optional header line in a test file: "// test-stdin: <printf format>" is piped to the test's stdin.
# A suite passes when it builds, exits 0, and prints no line starting with FAIL.
# A line starting with the word "skip" or "ok   skip" (then a space, a colon or the line end) is a check that was not run: the suite is reported as "skip", not "ok".
# When CI is set that is a failure, unless the line matches the regular expression in ALLOW_SKIP.
set -u
shopt -s nullglob
cd "$(dirname "$0")/.."
. tests/fixtures/clean_env.sh
logs=build/test-logs
mkdir -p "$logs"
home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT
total_fail=0
total_skip=0
skip_re='^(ok +)?skip([ :]|$)'
# stock macOS has no `timeout`: use coreutils' gtimeout if present, else run without a limit
if command -v timeout >/dev/null; then TO="timeout 300"; elif command -v gtimeout >/dev/null; then TO="gtimeout 300"; else TO=""; fi
built_main=0
for t in tests/*_test.goose tests/*_test.sh; do
    n=$(basename "$t"); n=${n%.goose}; n=${n%.sh}
    if [ $# -gt 0 ] && [[ "$n" != *"$1"* ]]; then continue; fi
    if [[ "$t" == *.sh ]]; then
        if [ $built_main = 0 ]; then
            if ! goose build jgoose.goose > "$logs/jgoose.build" 2>&1; then
                echo "BUILD-FAIL jgoose"; tail -20 "$logs/jgoose.build"; total_fail=$((total_fail+1)); continue
            fi
            built_main=1
        fi
        $TO bash "$t" > "$logs/$n.out" 2>&1
        rc=$?
    else
        if grep -q '^// live-test' "$t" && [ "${LIVE:-0}" != 1 ]; then echo "skip $n (live, set LIVE=1)"; continue; fi
        if ! goose build "$t" > "$logs/$n.build" 2>&1; then
            echo "BUILD-FAIL $n"; tail -20 "$logs/$n.build"; total_fail=$((total_fail+1)); continue
        fi
        stdin_fmt=$(sed -n 's|^// test-stdin: ||p' "$t" | head -1)
        mkdir -p "$home/$n"
        # shellcheck disable=SC2059
        printf "$stdin_fmt" | JGOOSE_HOME="$home/$n" $TO "./tests/$n" > "$logs/$n.out" 2>&1
        rc=$?
    fi
    s=$(grep -cE "$skip_re" "$logs/$n.out")
    p=$(grep -E '^(PASS|ok )' "$logs/$n.out" | grep -cvE "$skip_re")
    f=$(grep -c '^FAIL' "$logs/$n.out")
    # skips nobody allowed: all of them outside CI are fine, in CI only the ones ALLOW_SKIP names
    bad=0
    if [ -n "${CI:-}" ] && [ "$s" -ne 0 ]; then
        if [ -n "${ALLOW_SKIP:-}" ]; then bad=$(grep -E "$skip_re" "$logs/$n.out" | grep -cvE "$ALLOW_SKIP"); else bad=$s; fi
    fi
    if [ "$rc" -ne 0 ] || [ "$f" -ne 0 ]; then
        echo "FAIL $n rc=$rc pass=$p fail=$f   (log: $logs/$n.out)"
        grep -A2 '^FAIL' "$logs/$n.out" | head -40
        total_fail=$((total_fail+1))
    elif [ "$bad" -ne 0 ]; then
        echo "FAIL $n checks=$p skipped=$s: $bad skipped in CI and not in ALLOW_SKIP   (log: $logs/$n.out)"
        grep -E "$skip_re" "$logs/$n.out" | sed 's/^/  /' | head -20
        total_fail=$((total_fail+1))
    elif [ "$s" -ne 0 ]; then
        echo "skip $n checks=$p skipped=$s"
        grep -E "$skip_re" "$logs/$n.out" | sed 's/^/  /' | head -20
        total_skip=$((total_skip+1))
    else
        echo "ok   $n checks=$p"
    fi
done
[ "$total_skip" -eq 0 ] || echo "suites with skipped checks: $total_skip"
echo "suites failed: $total_fail"
[ "$total_fail" -eq 0 ]
