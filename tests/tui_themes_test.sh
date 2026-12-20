#!/usr/bin/env bash
# End-to-end: /themes: the picker with live preview, the saved choice and every shape (real ./jgoose in tmux + fake provider).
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
say a '/themes'; wait_for a 'gold  ' 5; check $? "/themes opens the colors" "$(cap a)"
[ "$(cap a | grep -E '^[╭│╰].*[╮│╯]$' | tail -8 | LC_ALL=C tr -d '\200-\277' | LC_ALL=C awk '{print length($0)}' | LC_ALL=C sort -u | wc -l)" -eq 1 ]; check $? "the box is even" "$(cap a)"
! ccap a | grep -qF "$lavender"; check $? "starts on the current color" "$(ccap a)"
key a Down; ccap a | grep -F "$lavender" | grep -qF 'Running'; check $? "previews the highlighted color" "$(ccap a)"
key a Escape; sleep 0.3; ! ccap a | grep -qF "$lavender" && ! grep -qs lavender "$cfg"; check $? "Esc puts the old color back" "$(ccap a)"
say a '/themes'; wait_for a 'gold  ' 5; key a Down; key a Enter
wait_for a 'breathing  ' 5; check $? "then the moving shapes" "$(cap a)"
key a Down; key a Down; cap a | grep -F 'Running npm test' | grep -q '[◜◝◞◟]'; check $? "previews the highlighted shape" "$(cap a)"
key a Enter; wait_for a 'theme: lavender · arc' 5; check $? "says what was chosen" "$(cap a)"
grep -qs '"theme":"lavender"' "$cfg" && grep -qs '"spinner":"arc"' "$cfg"; check $? "saves the choice" "$(cat "$cfg" 2>&1)"

open_win b a --yes
ccap b | grep -F 'normal' | grep -qF "$lavender"; check $? "a new window starts with it" "$(ccap b)"
say b 'BASHCMD: sleep 3'; wait_for b 'Running sleep 3' 5
seen=$(for _ in 1 2 3 4 5 6 7 8; do cap b | grep -F 'Running sleep 3' | grep -F 'esc to stop' | grep -o '[◜◝◞◟]'; sleep 0.15; done | LC_ALL=C sort -u | wc -l)
[ "$seen" -ge 2 ]; check $? "the chosen shape moves while a command runs" "$seen shapes, $(cap b)"
wait_for b 'Done in' 8
say b '/themes mist pulse'; wait_for b 'theme: mist · pulse' 5; check $? "sets both by name" "$(cap b)"
say b '/themes nope'; wait_for b 'unknown theme' 5; check $? "names an unknown theme" "$(cap b)"
grep -qs '"theme":"mist"' "$cfg" && grep -qs '"spinner":"pulse"' "$cfg"; check $? "an unknown theme changes nothing" "$(cat "$cfg" 2>&1)"
printf '/themes sky\n/themes\n/quit\n' | JGOOSE_HOME="$work/p" "$bin" --plain > "$work/plain" 2>&1
grep -qF '* sky' "$work/plain"; check $? "works in plain mode" "$(cat "$work/plain")"
[ $fails = 0 ]
