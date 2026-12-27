#!/usr/bin/env bash
# The starter tasks in bench/tasks are fair: every check fails on the starting files and passes on a correct fix.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd); work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; fails=$((fails + 1)); fi; }
fix() { # the reference fix for each task
    case "$1" in
        sum-range) sed -i.bak 's/-lt/-le/' sum.sh ;;
        shout-flag) printf '#!/bin/sh\nif [ "$1" = --shout ]; then echo "hello $2" | tr a-z A-Z; else echo "hello $1"; fi\n' > greet.sh ;;
        total-prices) awk -F, 'NR > 1 { s += $2 } END { print s }' data.csv > total.txt ;;
        rename-function) for f in *.sh; do sed -i.bak 's/old_name/print_ok/' "$f"; done; rm -f *.bak ;;
        fizzbuzz) printf '#!/bin/sh\ni=1\nwhile [ $i -le $1 ]; do\n  if [ $((i %% 15)) = 0 ]; then echo FizzBuzz; elif [ $((i %% 3)) = 0 ]; then echo Fizz; elif [ $((i %% 5)) = 0 ]; then echo Buzz; else echo $i; fi\n  i=$((i + 1))\ndone\n' > fizz.sh ;;
        *) return 1 ;;
    esac
}
n=0
for d in "$root"/bench/tasks/*/; do
    t=$(basename "$d"); n=$((n + 1))
    [ -f "$d/prompt.txt" ] && [ -f "$d/check.sh" ] && [ -d "$d/repo" ]; check $? "$t: has prompt.txt, check.sh and repo/"
    w="$work/$t"; mkdir -p "$w"; cp -R "$d/repo/." "$w/"
    ! (cd "$w" && sh "$d/check.sh" >/dev/null 2>&1); check $? "$t: the check fails on the starting files"
    (cd "$w" && fix "$t") && (cd "$w" && sh "$d/check.sh" >/dev/null 2>&1); check $? "$t: the check passes on a correct fix"
done
[ "$n" -ge 5 ]; check $? "at least 5 starter tasks"
[ "$fails" = 0 ]
