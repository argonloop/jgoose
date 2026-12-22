#!/usr/bin/env bash
# End-to-end: /ui palette and spinner previews, persistence and legacy settings (real ./jgoose in tmux + fake provider).
# Usage: tests/tui_themes_test.sh   (JGOOSE_BIN=path tests another binary)
set -u
root=$(pwd)
bin="${JGOOSE_BIN:-$root/jgoose}"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
command -v tmux >/dev/null || { echo "ok   skip: tmux unavailable"; exit 0; }
work=$(mktemp -d)
sock="jgoose-themes-$$"
port=$((20000 + RANDOM % 20000))
python3 "$root/tests/fixtures/fake_provider.py" "$port" "$work/requests.log" 2>/dev/null &
srv=$!
trap 'tmux -L "$sock" kill-server 2>/dev/null; kill $srv 2>/dev/null; rm -rf "$work"' EXIT
for _ in $(seq 50); do (echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null && break; sleep 0.1; done
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
export JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model JGOOSE_SANDBOX=off
tmux -L "$sock" -f /dev/null new-session -d -s keep "sleep 300"

cap() { tmux -L "$sock" capture-pane -p -t "$1"; }
hex() { local s=$1; shift; tmux -L "$sock" send-keys -t "$s" -H "$@"; }
wait_for() { # session text seconds
    for _ in $(seq $(($3 * 10))); do cap "$1" | grep -qF -- "$2" && return 0; sleep 0.1; done; return 1; }
open_win() { # session flags
    mkdir -p "$work/$1/proj"
    tmux -L "$sock" new-session -d -x 120 -y 40 -s "$1" -c "$work/$1/proj" -e JGOOSE_HOME="$work/$1/home" "$bin $2"
    wait_for "$1" "normal" 10; }
say() { tmux -L "$sock" send-keys -t "$1" -l "$2"; sleep 0.3; tmux -L "$sock" send-keys -t "$1" Enter; }
fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; echo "$3"; fails=$((fails+1)); fi; }
ccap() { tmux -L "$sock" capture-pane -e -p -t "$1"; }
key() { tmux -L "$sock" send-keys -t "$1" "$2"; sleep 0.4; }
export COLORTERM=truecolor
open_win() { # session home flags
    mkdir -p "$work/proj"
    tmux -L "$sock" new-session -d -x 120 -y 40 -s "$1" -c "$work/proj" -e COLORTERM=truecolor -e JGOOSE_HOME="$work/$2" "$bin $3"
    wait_for "$1" "normal" 10; }
lavender='205;184;245'
cfg="$work/a/config.json"

open_win a a --yes
say a '/ui'; wait_for a '3. Swarm' 5; check $? "/ui opens the workspace picker" "$(cap a)"
[ "$(cap a | grep -E '^[╭│╰].*[╮│╯]$' | LC_ALL=C tr -d '\200-\277' | LC_ALL=C awk '{print length($0)}' | LC_ALL=C sort -u | wc -l)" -eq 1 ]; check $? "the box is even" "$(cap a)"
cap a | grep -F 'Focus' | grep -q '[◜◝◞◟]'; check $? "Focus previews the arc" "$(cap a)"
key a Down; ccap a | grep -F '207;211;222' | grep -qF 'Minimal'; check $? "Minimal previews mist" "$(ccap a)"
key a Down; ccap a | grep -F "$lavender" | grep -qF 'Swarm'; check $? "Swarm previews lavender" "$(ccap a)"
key a Escape; sleep 0.3; ! ccap a | grep -qF "$lavender" && ! grep -qs '"tui"' "$cfg"; check $? "Esc restores colors" "$(ccap a)"
say a '/ui swarm'; wait_for a 'Workspace: Swarm' 5; check $? "direct selection" "$(cap a)"
grep -qs '"tui":"swarm"' "$cfg" && ! grep -Eq '"(ui|theme|spinner)"' "$cfg"; check $? "one preference controls the whole workspace" "$(cat "$cfg" 2>&1)"
open_win b a --yes
ccap b | grep -F 'normal' | grep -qF "$lavender"; check $? "a new window starts with it" "$(ccap b)"
say b 'BASHCMD: sleep 3'; wait_for b 'Running sleep 3' 5
seen=$(for _ in 1 2 3 4 5 6 7 8; do cap b | grep -F 'Running sleep 3' | grep -F 'esc to stop' | grep -o '[⣾⣽⣻⢿⡿⣟⣯⣷]'; sleep 0.15; done | LC_ALL=C sort -u | wc -l)
[ "$seen" -ge 2 ]; check $? "Swarm ring moves while a command runs" "$seen shapes, $(cap b)"
wait_for b 'Done in' 8
mkdir -p "$work/old"
printf '{"tui":"mission","theme":"gold","spinner":"square","ui":"cards"}' > "$work/old/config.json"
open_win old old --yes
ccap old | grep -F 'TASK' | grep -qF "$lavender"; check $? "legacy Mission migrates regardless of key order" "$(cap old)"
printf '/help\n/quit\n' | JGOOSE_HOME="$work/p" "$bin" --plain > "$work/plain" 2>&1
grep -qF '/ui' "$work/plain" && ! grep -Eq '/(themes|tui) ' "$work/plain"; check $? "help lists one workspace command" "$(cat "$work/plain")"
[ $fails = 0 ]
