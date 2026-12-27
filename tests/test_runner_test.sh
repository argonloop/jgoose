#!/usr/bin/env bash
# The test runner itself: a check that was skipped is reported as skipped, and is a failure in CI.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }

mkdir -p "$work/repo/scripts" "$work/repo/tests/fixtures" "$work/bin"
cp "$root/tests/fixtures/clean_env.sh" "$work/repo/tests/fixtures/"
cp "$root/scripts/test.sh" "$work/repo/scripts/test.sh"
printf '#!/bin/sh\nexit 0\n' > "$work/bin/goose"; chmod +x "$work/bin/goose"   # nothing to build here
printf 'echo "ok   one"\necho "ok   skip: tmux unavailable"\n' > "$work/repo/tests/part_test.sh"
printf 'echo "ok   one"\necho "ok   two"\n' > "$work/repo/tests/full_test.sh"
printf 'echo "ok   skip_dir"\necho "ok   skips are counted"\necho "PASS skip-list"\n' > "$work/repo/tests/named_test.sh"   # checks whose names start with "skip"
printf 'echo "skip everything (no backend)"\n' > "$work/repo/tests/none_test.sh"
go() { ( cd "$work/repo" && env -u CI -u ALLOW_SKIP PATH="$work/bin:$PATH" "$@" bash scripts/test.sh 2>&1 ); }

out=$(go); rc=$?
[ $rc = 0 ]; check $? "a skipped check does not fail a run outside CI" "rc=$rc $out"
has "$out" "ok   full_test checks=2"; check $? "a suite without skips is ok" "$out"
has "$out" "ok   named_test checks=3"; check $? "a passed check whose name starts with skip is not a skip" "$out"
has "$out" "skip part_test checks=1 skipped=1" && has "$out" "tmux unavailable"; check $? "a suite with a skipped check says so, with the reason" "$out"
has "$out" "skip none_test checks=0 skipped=1"; check $? "a suite that ran nothing is not ok" "$out"
has "$out" "suites with skipped checks: 2"; check $? "the summary counts them" "$out"

out=$(go CI=true); rc=$?
[ $rc != 0 ] && has "$out" "FAIL part_test" && has "$out" "FAIL none_test" && has "$out" "ok   full_test" && has "$out" "ok   named_test"; check $? "in CI a skipped check fails the run" "rc=$rc $out"
out=$(go CI=true ALLOW_SKIP='tmux unavailable|no backend'); rc=$?
[ $rc = 0 ] && has "$out" "skip part_test"; check $? "ALLOW_SKIP names the skips CI accepts" "rc=$rc $out"
out=$(go CI=true ALLOW_SKIP='tmux unavailable'); rc=$?
[ $rc != 0 ] && has "$out" "FAIL none_test" && ! has "$out" "FAIL part_test"; check $? "a skip ALLOW_SKIP does not name still fails" "rc=$rc $out"
printf 'echo "FAIL broken"\necho "ok   skip: x"\n' > "$work/repo/tests/bad_test.sh"
out=$(go); rc=$?
[ $rc != 0 ] && has "$out" "FAIL bad_test"; check $? "a failing suite still fails" "rc=$rc $out"

# settings of the calling shell do not reach a test, and a test cannot write to the git config of the user
mkdir -p "$work/xdg/git"; echo '# mine' > "$work/xdg/git/config"; echo '# mine' > "$work/global"
cat > "$work/repo/tests/leak_test.sh" <<'EOF'
mkdir -p fakehome; HOME="$PWD/fakehome" git config --global leak.probe yes
env | grep -E '^(JGOOSE_|GIT_CONFIG|XDG_CONFIG_HOME)' | sort
echo "ok   ran"
EOF
go JGOOSE_UNTRUSTED='a web page' JGOOSE_SANDBOX=on JGOOSE_BIN=/x/jgoose XDG_CONFIG_HOME="$work/xdg" GIT_CONFIG_GLOBAL="$work/global" >/dev/null
out=$(cat "$work/repo/build/test-logs/leak_test.out")
[ "$out" = "$(printf 'JGOOSE_BIN=/x/jgoose\nok   ran')" ]; check $? "inherited settings are cleared, JGOOSE_BIN is kept" "$out"
out=$(cat "$work/xdg/git/config" "$work/global")
[ "$out" = "$(printf '# mine\n# mine')" ] && grep -q probe "$work/repo/fakehome/.gitconfig"; check $? "git config --global in a test stays in its fake HOME" "$out"
out=$(grep -L 'fixtures/clean_env.sh' "$root"/tests/*_test.sh)
[ -z "$out" ]; check $? "every shell test clears them when it is run directly too" "$out"

[ $fails = 0 ]
