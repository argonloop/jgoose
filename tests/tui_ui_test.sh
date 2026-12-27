#!/usr/bin/env bash
# End-to-end: /ui workspaces, backwards-compatible layouts, the picker with live preview, the saved
# choice, plain mode, and the start box with a long folder (real ./jgoose in tmux + fake provider).
# The sections run in separate windows at the same time.
# Usage: tests/tui_ui_test.sh   (JGOOSE_BIN=path tests another binary)
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
bin="${JGOOSE_BIN:-$root/jgoose}"
case "$bin" in /*) ;; *) bin="$root/$bin" ;; esac   # the windows start in other folders
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
command -v tmux >/dev/null || { echo "ok   skip: tmux unavailable"; exit 0; }
work=$(mktemp -d)
sock="jgoose-ui-$$"
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'tmux -L "$sock" kill-server 2>/dev/null; stop_fake_provider; rm -rf "$work"' EXIT
start_fake_provider "$work/requests.log" || exit 1
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
export JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model JGOOSE_SANDBOX=off
tmux -L "$sock" -f /dev/null new-session -d -s keep "sleep 300"
W=100

t() { printf "=%s:" "$1"; }   # exact session name: "k" must never mean "keep" or "k2"
cap() { tmux -L "$sock" capture-pane -p -t "$(t "$1")"; }
wait_for() { # session text seconds
    for _ in $(seq $(($3 * 10))); do cap "$1" | grep -qF -- "$2" && return 0; sleep 0.1; done; return 1; }
open_win() { # session home dir flags
    mkdir -p "$3"
    if [ -n "${5:-}" ]; then
        mkdir -p "$work/home-$2"
        printf '{"ui":"%s"}\n' "$5" > "$work/home-$2/config.json"
    fi
    tmux -L "$sock" new-session -d -x $W -y 60 -s "$1" -c "$3" -e JGOOSE_HOME="$work/home-$2" "$bin $4"
    wait_for "$1" "normal" 30; }   # a wait ends as soon as the text appears; slow CI runners need the margin
say() { # types the text, waits until it shows in the input box, then presses Enter; fails if it never shows
    tmux -L "$sock" send-keys -t "$(t "$1")" -l "$2"; wait_for "$1" "$2" 10; local rc=$?
    tmux -L "$sock" send-keys -t "$(t "$1")" Enter; return $rc; }
key() { tmux -L "$sock" send-keys -t "$(t "$1")" "$2"; sleep 0.4; }
# results go to a file per section, so the sections can run at once
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; echo "$3" | sed 's/^/     /'; fi; }
widest() { tmux -L "$sock" capture-pane -J -p -t "$(t "$1")" |   # -J: a line tmux wrapped counts at its full width
    LC_ALL=C tr -d '\200-\277' | LC_ALL=C awk '{ if (length($0) > m) m = length($0) } END { print m + 0 }'; }
md() { # paste a message that the fake model echoes back as markdown
    printf 'Here it is:\n\n## Markdown basics\n\nSome text.\n\n- **bold** words\n\n```sh\necho hello\n```' > "$work/md.$1"
    tmux -L "$sock" load-buffer -b "m$1" "$work/md.$1"; tmux -L "$sock" paste-buffer -p -b "m$1" -t "$(t "$1")"; sleep 0.5
    tmux -L "$sock" send-keys -t "$(t "$1")" Enter; wait_for "$1" "echo hello" 20; }
conversation() { # session style
    say "$1" 'WRITE a small file'; wait_for "$1" 'done writing' 20
    say "$1" 'BASHCMD: printf "line one\nline two\nline three\n"'; wait_for "$1" 'bash said' 20
    md "$1"; sleep 0.5; }

style_classic() {
    open_win c c "$work/c/proj" "--allow bash,write" classic; conversation c
    cap c | grep -qF '● write(out.txt)' && cap c | grep -qF '⎿ created 15 bytes to out.txt'
    check $? "classic: unchanged marks, tool paths from the project folder" "$(cap c)"
    [ "$(widest c)" -le $W ]; check $? "classic: no line wider than the window" "$(cap c)"
}
style_airy() {
    open_win a a "$work/a/proj" "--allow bash,write" airy; conversation a
    cap a | grep -qF '┃ WRITE a small file'; check $? "airy: your messages get a bar" "$(cap a)"
    cap a | grep -E '● Write  out\.txt +[0-9.]+s$' >/dev/null; check $? "airy: tool name, path and time on the right" "$(cap a)"
    ! cap a | grep -qF '⎿' && cap a | grep -A1 'Markdown basics' | grep -qF '───'; check $? "airy: no ⎿, headings underlined" "$(cap a)"
    cap a | grep -E '^    echo hello' >/dev/null && ! cap a | grep -qF '╭─ sh'; check $? "airy: code without a box" "$(cap a)"
    [ "$(widest a)" -le $W ]; check $? "airy: no line wider than the window" "$(cap a)"
}
style_compact() {
    open_win p p "$work/p/proj" "--allow bash,write" compact; conversation p
    cap p | grep -qF '› WRITE a small file' && cap p | grep -E '✓ write out\.txt · [0-9.]+s' >/dev/null
    check $? "compact: one line per tool call" "$(cap p)"
    cap p | grep -qF 'created 15 bytes to out.txt · +1 -0' && cap p | grep -qF 'line one · +2 more lines'
    check $? "compact: output summed up in one line" "$(cap p)"
    cap p | grep -qF '│ echo hello' && ! cap p | grep -qE '^    line (two|three)'; check $? "compact: code behind a bar, output lines hidden" "$(cap p)"
    [ "$(widest p)" -le $W ]; check $? "compact: no line wider than the window" "$(cap p)"
}
style_cards() {
    open_win d d "$work/d/proj" "--allow bash,write" cards; conversation d
    cap d | grep -E '╭─ write · out\.txt ─+ [0-9.]+s$' >/dev/null && cap d | grep -qE '^  ╰─$'
    check $? "cards: each tool call framed" "$(cap d)"
    cap d | grep -qE '^ you +WRITE a small file' && cap d | grep -qE '^ goose done writing'
    check $? "cards: every speaker named" "$(cap d)"
    [ "$(cap d | grep -E '^[╭│╰].*[╮│╯]$' | head -3 | LC_ALL=C tr -d '\200-\277' | LC_ALL=C awk '{print length($0)}' | LC_ALL=C sort -u | wc -l)" -eq 1 ]
    check $? "cards: the start box is even" "$(cap d | head -4)"
    [ "$(widest d)" -le $W ]; check $? "cards: no line wider than the window" "$(cap d)"
}
style_focus() {
    open_win f f "$work/f/proj" "--allow bash,write" focus; conversation f
    ! cap f | sed '$d' | grep -qF '●' && ! cap f | grep -qF 'created 15 bytes' && cap f | grep -qE '^    write out\.txt  [0-9.]+s'
    check $? "focus: no marks, tool output hidden" "$(cap f)"
    ! cap f | grep -qF 'ctrl+r history'; check $? "focus: no key hints in the footer" "$(cap f | tail -2)"
    [ "$(widest f)" -le $W ]; check $? "focus: no line wider than the window" "$(cap f)"
}
picker() {
    open_win k k "$work/k/proj" "--allow write"
    say k 'WRITE a small file'; check $? "the first message reaches the input box" "$(cap k)"
    wait_for k 'done writing' 20; check $? "the first message gets its answer" "$(cap k)"
    say k '/ui'; wait_for k '3. Swarm' 5 && cap k | grep -qF '❯ 1. Focus'; check $? "Focus is the default selection" "$(cap k)"
    key k Down; wait_for k '✓ write out.txt' 5; check $? "Minimal previews compact tools" "$(cap k)"
    key k Down; wait_for k 'No subagents yet' 5; check $? "Swarm previews the agent dashboard" "$(cap k)"
    key k Escape; wait_for k 'context ' 5 && ! cap k | grep -qF 'No subagents yet' && ! grep -qs '"tui"' "$work/home-k/config.json"
    check $? "Esc restores Focus without writing config" "$(cap k)"
    say k '/ui'; wait_for k '3. Swarm' 5; key k Down; key k Enter
    wait_for k 'Workspace: Minimal' 5 && grep -qs '"tui":"minimal"' "$work/home-k/config.json"; check $? "Enter saves Minimal" "$(cap k)"
    say k '/ui nope'; wait_for k 'Unknown workspace' 5 && grep -qs '"tui":"minimal"' "$work/home-k/config.json"
    check $? "an unknown workspace changes nothing" "$(cap k)"
    open_win k2 k "$work/k/proj" "--allow write"
    say k2 'WRITE a small file'; wait_for k2 'done writing' 20
    cap k2 | grep -qF '✓ write out.txt'; check $? "a new window starts in the saved layout" "$(cap k2)"
}
# true when the window shows the light background, in 24-bit or in 256 colours
light_bg() { tmux -L "$sock" capture-pane -e -p -t "$(t "$1")" | grep -qE '48;(2;250;250;248|5;231)m'; }
workspaces() {
    open_win w w "$work/w/proj" --yes
    say w '/ui focus'; wait_for w 'Workspace: Focus' 5 && cap w | grep -qF 'context ' && grep -qs '"tui":"focus"' "$work/home-w/config.json"
    check $? "Focus has a context meter" "$(cap w)"
    say w 'WRITE a small file'; wait_for w 'done writing' 20 && ! cap w | grep -qF 'created 15 bytes'
    check $? "Focus collapses tool output" "$(cap w)"
    key w C-o; wait_for w 'created 15 bytes' 5; check $? "Ctrl+O expands previews" "$(cap w)"
    key w C-o; say w '/ui minimal'; wait_for w 'CHANGES 1' 5 && cap w | grep -qE 'M out\.txt +\+1 −0' && cap w | grep -qF 'created 15 bytes'
    check $? "Minimal opens the edits panel once there are edits" "$(cap w)"
    cap w | grep -qE '✓ write out\.txt +\+1 −0'; check $? "Minimal edit rows show the line counts" "$(cap w)"
    key w C-b; say w 'WRITE it again'; sleep 2; ! cap w | grep -qF 'CHANGES'
    check $? "Ctrl+B hides the panel and the next edit keeps it hidden" "$(cap w)"
    say w '/ui'; wait_for w '❯ 2. Minimal' 5; key w 3
    wait_for w 'No subagents yet' 5 && grep -qs '"tui":"swarm"' "$work/home-w/config.json"
    check $? "number key saves Swarm with its own panel state" "$(cap w)"
    open_win w2 w "$work/w/proj" --yes
    wait_for w2 'No subagents yet' 5; check $? "new windows restore the workspace" "$(cap w2)"
    ! light_bg w2; check $? "dark is the default" "$(cap w2)"
    say w2 '/ui light'; wait_for w2 'Appearance: light' 5 && light_bg w2 && grep -qs '"appearance":"light"' "$work/home-w/config.json"
    check $? "/ui light switches the colours and saves the choice" "$(cap w2)"
    open_win w3 w "$work/w/proj" --yes
    wait_for w3 'No subagents yet' 5 && light_bg w3; check $? "new windows restore light mode and the workspace" "$(cap w3)"
    say w3 '/ui dark'; wait_for w3 'Appearance: dark' 5 && ! light_bg w3 && grep -qs '"appearance":"dark"' "$work/home-w/config.json" \
        && grep -qs '"tui":"swarm"' "$work/home-w/config.json"
    check $? "/ui dark switches back and keeps the workspace" "$(cap w3)"
    tmux -L "$sock" resize-window -t "$(t w2)" -x 70 -y 24; sleep 0.5
    cap w2 | sed -n 2p | grep -q '^  TASK  ' && [ "$(widest w2)" -le 70 ]
    check $? "narrow windows keep the dashboard above the chat" "$(cap w2)"
    tmux -L "$sock" resize-window -t "$(t w2)" -x 40 -y 15; sleep 0.5
    say w2 '/ui'; wait_for w2 '3. Swarm' 5 && ! cap w2 | grep -qF 'No subagents yet' && [ "$(widest w2)" -le 40 ]
    check $? "short windows hide the panel and fit the picker" "$(cap w2)"
}
# the terminal's own background picks the colours until the user does
background() {
    mkdir -p "$work/b/proj" "$work/home-b"; echo '{"tui":"focus"}' > "$work/home-b/config.json"
    tmux -L "$sock" new-session -d -x $W -y 30 -s b -c "$work/b/proj" -e JGOOSE_HOME="$work/home-b" "sleep 1; exec $bin"
    tmux -L "$sock" set-option -p -t "$(t b)" window-style 'bg=#ffffff'
    wait_for b normal 30; for _ in $(seq 30); do light_bg b && break; sleep 0.1; done
    light_bg b && ! cap b | grep -q 'rgb:'; check $? "a light terminal gets the light colours, and its answer is not typed" "$(cap b)"
    ! grep -qs '"appearance"' "$work/home-b/config.json"; check $? "the terminal's answer is not saved" "$(cat "$work/home-b/config.json")"
    say b '/ui dark'; wait_for b 'Appearance: dark' 5; key b C-c; key b C-c
    tmux -L "$sock" new-session -d -x $W -y 30 -s b2 -c "$work/b/proj" -e JGOOSE_HOME="$work/home-b" "sleep 1; exec $bin"
    tmux -L "$sock" set-option -p -t "$(t b2)" window-style 'bg=#ffffff'
    wait_for b2 normal 30; sleep 0.5; ! light_bg b2; check $? "a saved /ui dark wins over a light terminal" "$(cap b2)"
}
# how a turn ended, and the edit rows of Swarm
endings() {
    mkdir -p "$work/home-e"; echo '{"tui":"swarm"}' > "$work/home-e/config.json"
    open_win e e "$work/e/proj" ""
    say e 'WRITE a small file'; wait_for e 'Allow write?' 20; sleep 0.8; key e Escape
    wait_for e '■ Denied' 5 && ! cap e | grep -qF '✓ Done'; check $? "a denied call does not end as done" "$(cap e)"
    [ "$(cap e | grep -cF "$work" || true)" -le 1 ] && cap e | tail -2 | grep -qF 'ctrl+o details'; check $? "Swarm names the folder once and hints at Ctrl+O" "$(cap e)"
    key e C-u; say e 'FAIL500'; wait_for e 'attempt 3/4' 30; [ "$(cap e | grep -c 'Retrying in')" = 1 ]; check $? "retries share one row" "$(cap e)"
    wait_for e '✗ Failed after' 90; check $? "a model error ends as failed" "$(cap e)"
    open_win e2 e "$work/e/proj" "--yes"
    say e2 'WRITE a small file'; wait_for e2 'done writing' 20; cap e2 | grep -qE 'Write +out\.txt.*\+1 −0'; check $? "Swarm edit rows show the line counts" "$(cap e2)"
}
long_folder() {
    local deep="$work/l/a-folder-with-a-rather-long-name/another-folder-with-a-long-name/and-one-more-for-good-measure"
    open_win l l "$deep" "" classic
    # every row of the box, from its top to its bottom, ends on the right edge at the same column
    cap l | LC_ALL=C awk '/╭/ { on = 1 } on { print } /╰/ { exit }' > "$work/box"
    [ "$(grep -c . "$work/box")" -ge 5 ] && ! grep -vqE '[╮│╯]$' "$work/box" &&
        [ "$(LC_ALL=C tr -d '\200-\277' < "$work/box" | LC_ALL=C awk '{print length($0)}' | LC_ALL=C sort -u | wc -l)" -eq 1 ]
    check $? "classic: a long folder stays inside the start box" "$(cap l | head -8)"
}
plain() {
    printf '/ui swarm\n/ui\n/quit\n' | JGOOSE_HOME="$work/q" "$bin" --plain > "$work/plain" 2>&1
    grep -qF '* Swarm' "$work/plain"; check $? "plain mode lists workspaces" "$(cat "$work/plain")"
}

pids=()
for s in style_classic style_airy style_compact style_cards style_focus picker workspaces background endings long_folder plain; do $s > "$work/res.$s" 2>&1 & pids+=($!); done
wait "${pids[@]}"   # not a bare wait: the fake provider runs in the background too
cat "$work"/res.*
! grep -q '^FAIL' "$work"/res.*
