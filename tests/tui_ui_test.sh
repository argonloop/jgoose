#!/usr/bin/env bash
# End-to-end: /ui chat layouts: each of the five drawn in a real window, the picker with live preview, the saved
# choice, plain mode, and the start box with a long folder (real ./jgoose in tmux + fake provider).
# The sections run in separate windows at the same time.
# Usage: tests/tui_ui_test.sh   (JGOOSE_BIN=path tests another binary)
set -u
root=$(pwd)
bin="${JGOOSE_BIN:-$root/jgoose}"
case "$bin" in /*) ;; *) bin="$root/$bin" ;; esac   # the windows start in other folders
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
command -v tmux >/dev/null || { echo "ok   skip: tmux unavailable"; exit 0; }
work=$(mktemp -d)
sock="jgoose-ui-$$"
port=$((20000 + RANDOM % 20000))
python3 "$root/tests/fixtures/fake_provider.py" "$port" "$work/requests.log" 2>/dev/null &
srv=$!
trap 'tmux -L "$sock" kill-server 2>/dev/null; kill $srv 2>/dev/null; rm -rf "$work"' EXIT
for _ in $(seq 50); do (echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null && break; sleep 0.1; done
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
    say "$1" "/ui $2"; wait_for "$1" "layout: $2" 5
    say "$1" 'WRITE a small file'; wait_for "$1" 'done writing' 20
    say "$1" 'BASHCMD: printf "line one\nline two\nline three\n"'; wait_for "$1" 'bash said' 20
    md "$1"; sleep 0.5; }

style_classic() {
    open_win c c "$work/c/proj" --yes; conversation c classic
    cap c | grep -qF '● write(out.txt)' && cap c | grep -qF '⎿ created 15 bytes to out.txt'
    check $? "classic: unchanged marks, tool paths from the project folder" "$(cap c)"
    [ "$(widest c)" -le $W ]; check $? "classic: no line wider than the window" "$(cap c)"
}
style_airy() {
    open_win a a "$work/a/proj" --yes; conversation a airy
    cap a | grep -qF '┃ WRITE a small file'; check $? "airy: your messages get a bar" "$(cap a)"
    cap a | grep -E '● Write  out\.txt +[0-9.]+s$' >/dev/null; check $? "airy: tool name, path and time on the right" "$(cap a)"
    ! cap a | grep -qF '⎿' && cap a | grep -A1 'Markdown basics' | grep -qF '───'; check $? "airy: no ⎿, headings underlined" "$(cap a)"
    cap a | grep -E '^    echo hello' >/dev/null && ! cap a | grep -qF '╭─ sh'; check $? "airy: code without a box" "$(cap a)"
    [ "$(widest a)" -le $W ]; check $? "airy: no line wider than the window" "$(cap a)"
}
style_compact() {
    open_win p p "$work/p/proj" --yes; conversation p compact
    cap p | grep -qF '› WRITE a small file' && cap p | grep -E '✓ write out\.txt · [0-9.]+s' >/dev/null
    check $? "compact: one line per tool call" "$(cap p)"
    cap p | grep -qF 'created 15 bytes to out.txt · +1 -0' && cap p | grep -qF 'line one · +2 more lines'
    check $? "compact: output summed up in one line" "$(cap p)"
    cap p | grep -qF '│ echo hello' && ! cap p | grep -qE '^    line (two|three)'; check $? "compact: code behind a bar, output lines hidden" "$(cap p)"
    [ "$(widest p)" -le $W ]; check $? "compact: no line wider than the window" "$(cap p)"
}
style_cards() {
    open_win d d "$work/d/proj" --yes; conversation d cards
    cap d | grep -E '╭─ write · out\.txt ─+ [0-9.]+s$' >/dev/null && cap d | grep -qE '^  ╰─$'
    check $? "cards: each tool call framed" "$(cap d)"
    cap d | grep -qE '^ you +WRITE a small file' && cap d | grep -qE '^ goose done writing'
    check $? "cards: every speaker named" "$(cap d)"
    [ "$(cap d | grep -E '^[╭│╰].*[╮│╯]$' | head -3 | LC_ALL=C tr -d '\200-\277' | LC_ALL=C awk '{print length($0)}' | LC_ALL=C sort -u | wc -l)" -eq 1 ]
    check $? "cards: the start box is even" "$(cap d | head -4)"
    [ "$(widest d)" -le $W ]; check $? "cards: no line wider than the window" "$(cap d)"
}
style_focus() {
    open_win f f "$work/f/proj" --yes; conversation f focus
    ! cap f | sed '$d' | grep -qF '●' && ! cap f | grep -qF 'created 15 bytes' && cap f | grep -qE '^    write out\.txt  [0-9.]+s'
    check $? "focus: no marks, tool output hidden" "$(cap f)"
    ! cap f | grep -qF 'ctrl+r history'; check $? "focus: no key hints in the footer" "$(cap f | tail -2)"
    [ "$(widest f)" -le $W ]; check $? "focus: no line wider than the window" "$(cap f)"
}
picker() {
    open_win k k "$work/k/proj" --yes
    say k 'WRITE a small file'; check $? "the first message reaches the input box" "$(cap k)"
    wait_for k 'done writing' 20; check $? "the first message gets its answer" "$(cap k)"
    say k '/ui'; wait_for k 'compact  ' 5; check $? "/ui lists the layouts" "$(cap k)"
    key k Down; wait_for k '┃ WRITE a small file' 10; check $? "the chat previews the highlighted layout" "$(cap k)"
    key k Escape; sleep 0.3; ! cap k | grep -qF '┃' && ! grep -qs '"ui"' "$work/home-k/config.json"
    check $? "Esc keeps the old layout" "$(cap k)"
    say k '/ui'; wait_for k 'compact  ' 5; key k Down; key k Down; key k Enter
    wait_for k 'layout: compact' 5 && grep -qs '"ui":"compact"' "$work/home-k/config.json"; check $? "Enter saves the layout" "$(cat "$work/home-k/config.json" 2>&1)"
    say k '/ui nope'; wait_for k 'unknown layout' 5 && grep -qs '"ui":"compact"' "$work/home-k/config.json"
    check $? "an unknown layout changes nothing" "$(cap k)"
    open_win k2 k "$work/k/proj" --yes
    say k2 'WRITE a small file'; wait_for k2 'done writing' 20
    cap k2 | grep -qF '✓ write out.txt'; check $? "a new window starts in the saved layout" "$(cap k2)"
}
long_folder() {
    local deep="$work/l/a-folder-with-a-rather-long-name/another-folder-with-a-long-name/and-one-more-for-good-measure"
    open_win l l "$deep" --yes
    # every row of the box, from its top to its bottom, ends on the right edge at the same column
    cap l | LC_ALL=C awk '/╭/ { on = 1 } on { print } /╰/ { exit }' > "$work/box"
    [ "$(grep -c . "$work/box")" -ge 5 ] && ! grep -vqE '[╮│╯]$' "$work/box" &&
        [ "$(LC_ALL=C tr -d '\200-\277' < "$work/box" | LC_ALL=C awk '{print length($0)}' | LC_ALL=C sort -u | wc -l)" -eq 1 ]
    check $? "classic: a long folder stays inside the start box" "$(cap l | head -8)"
}
plain() {
    printf '/ui airy\n/ui\n/quit\n' | JGOOSE_HOME="$work/q" "$bin" --plain > "$work/plain" 2>&1
    grep -qF '* airy' "$work/plain"; check $? "plain mode lists the layouts" "$(cat "$work/plain")"
}

pids=()
for s in style_classic style_airy style_compact style_cards style_focus picker long_folder plain; do $s > "$work/res.$s" 2>&1 & pids+=($!); done
wait "${pids[@]}"   # not a bare wait: the fake provider runs in the background too
cat "$work"/res.*
! grep -q '^FAIL' "$work"/res.*
