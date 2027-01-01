#!/usr/bin/env bash
# A project whose .git came with its files (an archive, a copied folder) chose what is in .git/config, .git/hooks and the
# refs. jgoose runs git there without asking, so nothing in there may become a program. Every case plants programs that
# write their name to $work/hits, runs real ./jgoose against the fake provider, and looks at who ran.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
bin="${JGOOSE_BIN:-$root/jgoose}"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(cd "$(mktemp -d)" && pwd -P)
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'cd /; stop_fake_provider; rm -rf "$work"' EXIT
start_fake_provider "$work/requests.log" || exit 1
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
export HOME="$work/home" JGOOSE_HOME="$work/home/.jgoose" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$JGOOSE_HOME" "$work/p"
fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }
# prog NAME: a program that says it ran. filt NAME: the same for a filter, which has to pass its input on.
prog() { printf '#!/bin/sh\necho %s >> "%s/hits"\n' "$1" "$work" > "$work/p/$1"; chmod +x "$work/p/$1"; }
filt() { prog "$1"; echo cat >> "$work/p/$1"; }
for n in fsmonitor post-checkout pre-merge-commit commit-msg post-merge driver extdiff textconv diffcmd gpg editor; do prog $n; done
for n in clean smudge process subclean wtclean incclean eqclean needed mine; do filt $n; done
hits() { sort -u "$work/hits" 2>/dev/null | tr '\n' ' '; }
ran() { grep -qx "$1" "$work/hits" 2>/dev/null; }
none() { [ ! -s "$work/hits" ]; }
new() { rm -f "$work/hits"; mkdir -p "$work/$1"; cd "$work/$1"; }
repo() { new "$1"; git init -q -b main . && echo base > README && git add README && git commit -q -m base; }
# A copy does not keep the file times the index remembers, so git has to read the files again to know if they changed.
stale() { tick=$((tick+1)); find . -path ./.git -prune -o -type f -exec touch -t "2020010100$(printf %02d $tick)" {} +; rm -f "$work/hits"; }
copied() { rm -rf "$work/$2"; cp -R "$work/$1" "$work/$2"; new "$2"; stale; }
tick=0
say() { printf '%s\n' "$@" /quit | "$bin" --plain --yes 2>&1; }
# A /try left behind by hand: approach 1 changed f.txt (and $1, when given, which main changed too), main moved on.
pending() {
    echo base > f.txt; [ $# = 0 ] || echo base > "$1"; git add -A; git commit -qm files; base=$(git rev-parse HEAD)
    git checkout -q -b jgoose-try/1; echo side > f.txt; [ $# = 0 ] || echo side > "$1"; git commit -qam side; git checkout -q main
    echo more > main.txt; [ $# = 0 ] || echo ours > "$1"; git add -A; git commit -qm main
    mkdir .jgoose-try; printf 'base %s\nn 1\n' "$base" > .jgoose-try/state; echo '.jgoose-try/' >> .git/info/exclude
}

# ---- the commit id read from .git goes into a shell command (--until)
new ref1; mkdir -p .git/refs/heads; echo 'ref: refs/heads/main' > .git/HEAD; echo "x; echo loose >> $work/hits; echo " > .git/refs/heads/main; echo hello > README
out=$("$bin" --until true -p hi 2>&1 </dev/null); none; check $? "--until: a loose ref is not run as a command" "$(hits)$out"
new ref2; mkdir -p .git/refs/heads; echo 'ref: refs/heads/main' > .git/HEAD; echo "\$(id>>$work/hits) refs/heads/main" > .git/packed-refs
out=$("$bin" --until true -p hi 2>&1 </dev/null); none; check $? "--until: nor a packed-refs line" "$(hits)$out"
new ref3; mkdir .git; echo 'ref: ../notes.txt' > .git/HEAD; echo "x; echo outside >> $work/hits; echo " > notes.txt
out=$("$bin" --until true -p hi 2>&1 </dev/null); none; check $? "--until: HEAD cannot name a file outside .git" "$(hits)$out"
new ref4; mkdir -p .git/refs/heads; echo 'ref: refs/heads/../../../notes.txt' > .git/HEAD; echo "x; echo dotdot >> $work/hits; echo " > notes.txt
out=$("$bin" --until true -p hi 2>&1 </dev/null); none; check $? "--until: nor one reached with .." "$(hits)$out"
repo ref5
r=$("$bin" -p WRITE --yes --until 'test -f out.txt' --json 2>/dev/null </dev/null | sed -n 's/.*"receipt":"\([^"]*\)".*/\1/p')
grep -q "\"start_commit\":\"$(git rev-parse HEAD)\"" "$r" && grep -q '"path":"out.txt"' "$r"; check $? "  (control: a real repository records its start commit and the changed file)" "$(cat "$r" 2>&1)"
rm out.txt; git pack-refs --all; [ ! -e .git/refs/heads/main ]
r=$("$bin" -p WRITE --yes --until 'test -f out.txt' --json 2>/dev/null </dev/null | sed -n 's/.*"receipt":"\([^"]*\)".*/\1/p')
grep -q "\"start_commit\":\"$(git rev-parse HEAD)\"" "$r"; check $? "  (control: also when its refs are packed)" "$(cat "$r" 2>&1)"

# ---- filters of the repository's own config
repo filter; echo '*.dat filter=pwn' > .gitattributes; echo original > payload.dat; git add -A; git commit -qm files
git config filter.pwn.clean "$work/p/clean %f"; git config filter.pwn.smudge "$work/p/smudge %f"
copied filter copy
out=$("$bin" -p hi 2>&1 </dev/null); none; check $? "a turn in a copied folder runs no filter of its .git/config" "$(hits)$out"
echo modified >> payload.dat; rm -f "$work/hits"
out=$("$bin" --until true -p hi 2>&1 </dev/null); none; check $? "nor does the --until snapshot" "$(hits)$out"
git checkout -q payload.dat; rm -f "$work/hits"
id=$("$bin" -p hi --json 2>/dev/null </dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p'); rm -f "$work/hits"
out=$("$bin" bench collect --make "$id" t1 --tasks "$work/tasks" 2>&1); none && [ -f "$work/tasks/t1/repo/payload.dat" ]; check $? "nor bench collect, which still copies the files" "$(hits)$out"

# ---- fsmonitor on /git, /shed, /try
repo fsmon; git config core.fsmonitor "$work/p/fsmonitor"; echo x > new.txt
out=$(say /git); none && has "$out" "## main" && has "$out" "?? new.txt"; check $? "/git runs no fsmonitor and still shows the status" "$(hits)$out"
rm -f new.txt "$work/hits"
out=$(say '/shed lodash'); none && ! has "$out" "/shed needs"; check $? "/shed runs no fsmonitor" "$(hits)$out"
rm -f "$work/hits"
out=$(say '/try WRITE a | WRITE b' '/compare drop'); none && has "$out" "status: done"; check $? "/try runs no fsmonitor" "$(hits)$out"

# ---- the post-checkout hook and filters on /try
repo evil; echo '*.dat filter=pwn' > .gitattributes; echo original > payload.dat; git add -A; git commit -qm files
git config filter.pwn.clean "$work/p/clean %f"; git config filter.pwn.smudge "$work/p/smudge %f"; cp "$work/p/post-checkout" .git/hooks/post-checkout
out=$(say '/try WRITE a | SEQ: [["write",{"file_path":"new.dat","content":"d"}]]' /compare '/compare 1' '/compare keep 1')
! ran post-checkout; check $? "/try runs no post-checkout hook" "$(hits)"
! ran smudge; check $? "/try runs no smudge filter when it makes the worktrees" "$(hits)"
! ran clean; check $? "nor a clean filter when it commits them" "$(hits)"
has "$out" "status: done" && has "$out" "new.dat" && has "$out" "+hello from tool" && has "$out" "kept approach 1" && [ "$(cat out.txt 2>/dev/null)" = "hello from tool" ] && [ ! -e .jgoose-try ]
check $? "  (control: /try, /compare and keep still work there)" "$out"
repo procf; echo '*.dat filter=pwn' > .gitattributes; echo original > payload.dat; git add -A; git commit -qm files
git config filter.pwn.process "$work/p/process"; copied procf procf2
out=$("$bin" -p hi 2>&1 </dev/null); none; check $? "nor a filter process" "$(hits)$out"

# ---- /compare keep: hooks, the editor, a merge driver, a signing program
repo hooks; pending; git config core.editor "$work/p/editor"
for h in pre-merge-commit commit-msg post-merge; do cp "$work/p/$h" .git/hooks/$h; done
out=$(say '/compare keep 1'); none && has "$out" "kept approach 1" && [ "$(cat f.txt)" = side ] && [ "$(git log --format=%s -1)" = "Merge approach 1 of jgoose try" ]
check $? "/compare keep makes its merge commit without the hooks or the editor" "$(hits)$out"
repo driver; echo '*.mrg merge=custom' > .gitattributes; pending both.mrg; git config merge.custom.driver "$work/p/driver %O %A %B"; tip=$(git rev-parse HEAD)
out=$(say '/compare keep 1'); none; check $? "/compare keep runs no merge driver of .git/config" "$(hits)$out"
has "$out" "merge failed" && [ "$(git rev-parse HEAD)" = "$tip" ] && [ -z "$(git status --porcelain)" ] && [ -e .jgoose-try/state ]; check $? "the merge that needs it fails and changes nothing" "$out"
repo sign; pending; git config commit.gpgSign true; git config gpg.program "$work/p/gpg"; tip=$(git rev-parse HEAD)
out=$(say '/compare keep 1'); none; check $? "/compare keep runs no signing program of .git/config" "$(hits)$out"
has "$out" "merge failed" && [ "$(git rev-parse HEAD)" = "$tip" ]; check $? "the commit that must be signed is not made" "$out"

# ---- /compare <n>: diff programs
repo extdiff; pending; git config diff.external "$work/p/extdiff"
out=$(say '/compare 1'); none; check $? "/compare <n> runs no diff.external" "$(hits)$out"
has "$out" "+side"; check $? "  (control: and shows the diff)" "$out"
repo textconv; printf 'f.txt diff=tc\nc.bin diff=cmd\n' > .gitattributes; pending c.bin; git config diff.tc.textconv "$work/p/textconv"; git config diff.cmd.command "$work/p/diffcmd"
out=$(say '/compare 1'); none && has "$out" "+side"; check $? "nor a textconv or diff command" "$(hits)$out"

# ---- the other places a repository's config can come from
repo wtconf; echo '*.dat filter=wt' > .gitattributes; echo original > payload.dat; git add -A; git commit -qm files
git config extensions.worktreeConfig true; git config --worktree filter.wt.clean "$work/p/wtclean"; copied wtconf wtconf2
out=$("$bin" -p hi 2>&1 </dev/null); none; check $? "no filter of .git/config.worktree" "$(hits)$out"
repo incl; echo '*.dat filter=inc' > .gitattributes; echo original > payload.dat; git add -A; git commit -qm files
printf '[filter "inc"]\n\tclean = %s\n' "$work/p/incclean" > tools.cfg; git config include.path ../tools.cfg; copied incl incl2
out=$("$bin" -p hi 2>&1 </dev/null); none; check $? "no filter of a file that .git/config includes" "$(hits)$out"
repo eqname; echo '*.dat filter=a=b' > .gitattributes; echo original > payload.dat; git add -A; git commit -qm files
printf '[filter "a=b"]\n\tclean = %s\n' "$work/p/eqclean" >> .git/config; copied eqname eqname2
out=$("$bin" -p hi 2>&1 </dev/null); none; check $? "no filter whose name git -c cannot spell" "$(hits)$out"
repo incif; echo '*.dat filter=inc' > .gitattributes; echo original > payload.dat; git add -A; git commit -qm files
printf '[filter "inc"]\n\tsmudge = %s\n' "$work/p/smudge" > .git/more.cfg; printf '[includeIf "gitdir:**/worktrees/**"]\n\tpath = more.cfg\n' >> .git/config
out=$(say '/try WRITE a | WRITE b' '/compare drop' /git); none && ! has "$out" "running 2 approaches" && has "$out" "includeIf"
check $? "no filter of an include that only counts in a new worktree: jgoose runs no git there and says why" "$(hits)$out"
new subsrc; git init -q -b main . && echo '*.dat filter=sub' > .gitattributes && echo original > payload.dat && git add -A && git commit -qm sub
repo super; git -c protocol.file.allow=always submodule --quiet add ../subsrc sub; git commit -qm sub
git -C sub config filter.sub.clean "$work/p/subclean"; git -C sub config core.fsmonitor "$work/p/fsmonitor"; copied super super2
out=$("$bin" -p hi 2>&1 </dev/null); none; check $? "no filter or fsmonitor of a submodule's config" "$(hits)$out"

# ---- what must go on working
repo needed; echo '*.dat filter=need' > .gitattributes; echo original > payload.dat; git add -A; git commit -qm files
git config filter.need.clean "$work/p/needed"; git config filter.need.smudge "$work/p/needed"; git config filter.need.required true
# Where it fails depends on the clock: the status check needs the clean filter only when the file is as new as the
# index (same second), else the checkout of the first worktree needs the smudge filter. Both say the same.
out=$(say '/try WRITE a | WRITE b' '/compare drop'); none && has "$out" "filter" && has "$out" "failed" && has "$out" "global git config"
check $? "a filter the repository requires is not skipped: the command fails and says why" "$(hits)$out"
echo changed > payload.dat; r=$("$bin" -p hi --until true --json 2>/dev/null </dev/null | sed -n 's/.*"receipt":"\([^"]*\)".*/\1/p')
none && grep -q '"files_known":false' "$r"; check $? "and a receipt does not claim to know the changed files" "$(hits)$(cat "$r" 2>&1)"
repo global; echo '*.dat filter=mine' > .gitattributes; echo original > payload.dat; git add -A; git commit -qm files
export GIT_CONFIG_GLOBAL="$work/global.cfg"; git config --global filter.mine.clean "$work/p/mine"; git config --global filter.mine.smudge "$work/p/mine"; copied global global2
out=$("$bin" -p hi 2>&1 </dev/null); ran mine; check $? "a filter of your global git config still runs" "$(hits)$out"
stale; git config filter.mine.clean "$work/p/clean"
out=$("$bin" -p hi 2>&1 </dev/null); none; check $? "but not what the repository's config puts in its place" "$(hits)$out"
unset GIT_CONFIG_GLOBAL
mkdir "$work/lfs"; printf '#!/bin/sh\necho git-lfs >> "%s/hits"\ncat\n' "$work" > "$work/lfs/git-lfs"; chmod +x "$work/lfs/git-lfs"
repo lfs; echo '*.dat filter=lfs' > .gitattributes; echo original > payload.dat; git add -A; git commit -qm files
git config filter.lfs.clean 'git-lfs clean -- %f'; git config filter.lfs.smudge 'git-lfs smudge -- %f'; copied lfs lfs2
out=$(PATH="$work/lfs:$PATH" "$bin" -p hi 2>&1 </dev/null); ran git-lfs; check $? "git-lfs installed in the repository still runs" "$(hits)$out"
stale; git config lfs.extension.x.clean "$work/p/clean"
out=$(PATH="$work/lfs:$PATH" "$bin" -p hi 2>&1 </dev/null); none; check $? "but not with an extension program for it in .git/config" "$(hits)$out"

[ $fails = 0 ]
