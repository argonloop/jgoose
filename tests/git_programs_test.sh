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
for n in nestfsmon nestdiff nestupload nestssh nestupdate upload; do prog $n; done
for n in nestclean nestsmudge; do filt $n; done
hits() { sort -u "$work/hits" 2>/dev/null | tr '\n' ' '; }
ran() { grep -qx "$1" "$work/hits" 2>/dev/null; }
none() { [ ! -s "$work/hits" ]; }
new() { rm -f "$work/hits"; mkdir -p "$work/$1"; cd "$work/$1"; }
repo() { new "$1"; git init -q -b main . && echo base > README && git add README && git commit -q -m base; }
# A copy does not keep the file times the index remembers, so git has to read the files again to know if they changed.
stale() { tick=$((tick+1)); find . -path ./.git -prune -o -type f -exec touch -t "20200101$(printf '%02d%02d' $((tick / 60)) $((tick % 60)))" {} +; rm -f "$work/hits"; }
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

# ---- a nested repository: it has a config of its own, which jgoose never looks at, so no git may start in there
# inner/ is a repository inside the project, recorded as a submodule. Its own config names the programs. git starts a
# git of its own in a submodule for many things, and says so in GIT_TRACE: "run_command: cd inner; ... git status".
new nsrc; git init -q -b main . && echo '*.dat filter=nest' > .gitattributes && echo one > payload.dat && git add -A && git commit -qm n1 && echo two > payload.dat && git commit -qam n2
n1=$(git rev-parse HEAD~1); n2=$(git rev-parse HEAD)
repo nest0; echo '*.dat filter=mine' > .gitattributes; echo original > outer.dat; git clone -q "$work/nsrc" inner
printf '[submodule "inner"]\n\tpath = inner\n\turl = ./inner\n' > .gitmodules; git add -A 2>/dev/null; git commit -qm inner
inside() { grep -qE 'run_command: cd [^;]*inner' "$work/trace" 2>/dev/null; }
quiet() { none && ! inside; }   # no program of the nested repository, and no git started in it
seen() { echo "$(hits)$(grep -E 'run_command: cd [^;]*inner' "$work/trace" 2>/dev/null | sed 's/.*run_command: //' | sort -u | head -3)"; }
again() { stale; rm -f "$work/trace"; }
J() { GIT_TRACE="$work/trace" "$bin" "$@"; }
tell() { printf '%s\n' "$@" /quit | GIT_TRACE="$work/trace" "$bin" --plain --yes 2>&1; }
# approach 1 of a /try left behind moved inner to its first commit and changed f.txt; main moved on, and changed f.txt too when $1 is "conflict"
repo_nested() {
    copied nest0 "$1"; echo base > f.txt; git add -A; git commit -qm files; base=$(git rev-parse HEAD)
    git checkout -q -b jgoose-try/1; git -C inner checkout -q "$n1"; echo side > f.txt; git add -A; git commit -qm side
    git checkout -q main; git -C inner checkout -q "$n2"; echo more > main.txt; [ "${2:-}" != conflict ] || echo ours > f.txt; git add -A; git commit -qm main
    mkdir .jgoose-try; printf 'base %s\nn 1\n' "$base" > .jgoose-try/state; echo '.jgoose-try/' >> .git/info/exclude
    arm
}
# the nested repository's own config names the programs; its files are as stale as everything in a copy
arm() {
    git -C inner config filter.nest.clean "$work/p/nestclean"; git -C inner config filter.nest.smudge "$work/p/nestsmudge"; git -C inner config core.fsmonitor "$work/p/nestfsmon"
    git -C inner config diff.external "$work/p/nestdiff"; git -C inner config remote.origin.uploadpack "$work/p/nestupload"; git -C inner config core.sshCommand "$work/p/nestssh"
    again
}
# everything the project's own config can say about submodules
hostile() {
    git config submodule.inner.ignore none; git config diff.ignoreSubmodules none; git config submodule.recurse true; git config status.submoduleSummary true
    git config diff.submodule diff; git config fetch.recurseSubmodules true; git config push.recurseSubmodules on-demand; git config submodule.active .
    git config submodule.inner.update "!$work/p/nestupdate"; git config submodule.inner.fetchRecurseSubmodules true
}
repo_nested n-none; git config submodule.inner.ignore none
out=$(J -p hi 2>&1 </dev/null); quiet; check $? "submodule.<name>.ignore=none in .git/config: a turn starts no git in the nested repository" "$(seen)$out"
repo_nested n-untracked; git config submodule.inner.ignore untracked
out=$(J -p hi 2>&1 </dev/null); quiet; check $? "nor with ignore=untracked" "$(seen)$out"
repo_nested n-modules; git config -f .gitmodules submodule.inner.ignore none; git commit -qam ignore; again
out=$(J -p hi 2>&1 </dev/null); quiet; check $? "nor with ignore=none in .gitmodules" "$(seen)$out"
again; out=$(tell '/compare keep 1'); quiet && has "$out" "kept approach 1"; check $? "and /compare keep merges there, where only .gitmodules names the key" "$(seen)$out"

repo_nested n-all; hostile
out=$(J -p hi 2>&1 </dev/null); quiet; check $? "every submodule key set against it: a turn" "$(seen)$out"
again; echo changed >> outer.dat; out=$(J --until true -p hi 2>&1 </dev/null); quiet; check $? "the --until snapshot" "$(seen)$out"
git checkout -q outer.dat; again; out=$(tell /git); quiet && has "$out" "## main"; check $? "/git" "$(seen)$out"
again; out=$(tell '/shed lodash'); quiet && ! has "$out" "/shed needs"; check $? "/shed" "$(seen)$out"
again; id=$(J -p hi --json 2>/dev/null </dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p'); again
out=$(J bench collect --make "$id" n1 --tasks "$work/tasks" 2>&1); quiet && [ -f "$work/tasks/n1/repo/outer.dat" ]; check $? "bench collect" "$(seen)$out"
again; out=$(tell '/compare 1'); quiet && has "$out" "+side" && has "$out" "+Subproject commit $n1"; check $? "/compare <n>, which shows the other commit of the submodule as a line" "$(seen)$out"
again; out=$(tell '/compare keep 1'); quiet && has "$out" "kept approach 1" && [ "$(cat f.txt)" = side ]; check $? "/compare keep" "$(seen)$out"
git -C inner checkout -q "$n1" 2>/dev/null; again   # the merge moved the submodule on: the tree has to be clean for /try
out=$(tell '/try WRITE a | WRITE b' '/compare drop'); quiet && has "$out" "status: done" && has "$out" "dropped 2"; check $? "/try" "$(seen)$out"

# one key at a time, where another command is the one that goes in
repo_nested n-diff; git config diff.submodule diff
out=$(tell '/compare 1'); quiet && has "$out" "+Subproject commit $n1"; check $? "diff.submodule=diff: /compare <n> starts no diff in the nested repository" "$(seen)$out"
repo_nested n-abort conflict; git config submodule.recurse true; git config submodule.inner.url ./inner; tip=$(git rev-parse HEAD)
out=$(tell '/compare keep 1'); quiet && has "$out" "merge failed" && [ "$(git rev-parse HEAD)" = "$tip" ] && [ -z "$(git status --porcelain --ignore-submodules=all)" ]
check $? "submodule.recurse=true: a merge that is taken back does not check out in the nested repository" "$(seen)$out"
copied nest0 n-add; arm; src="$work/n-add/inner"
out=$(printf '/try SEQ: [["bash",{"command":"cp -R %s/. inner/ && echo new > n.txt"}]] | WRITE b\n/compare 1\n/compare drop\n/quit\n' "$src" | GIT_TRACE="$work/trace" "$bin" --plain --yes --no-sandbox 2>&1)
quiet && has "$out" "n.txt" && has "$out" "+new"; check $? "/try commits an approach that put a repository where the submodule goes, and starts no git in it" "$(seen)$out"

# a missing object is not fetched with a program of the repository's config
repo lazy; echo first > big.txt; git add -A; git commit -qm big; blob=$(git rev-parse HEAD:big.txt); git init -q --bare "$work/origin.git"
git config remote.origin.url ssh://localhost/x; git config remote.origin.promisor true; git config remote.origin.partialclonefilter blob:none; git config core.sshCommand "$work/p/nestssh"
rm -f ".git/objects/$(echo "$blob" | cut -c1-2)/$(echo "$blob" | cut -c3-)"
out=$(tell '/try WRITE a | WRITE b' '/compare drop'); none && has "$out" "git worktree add failed"; check $? "a repository that says it is a partial clone: /try fetches nothing with its ssh command, and fails" "$(hits)$out"
git config remote.origin.url "$work/origin.git"; git config remote.origin.uploadpack "$work/p/upload"; rm -rf "$work/hits" .jgoose-try; git worktree prune; git branch -q -D jgoose-try/1 jgoose-try/2 2>/dev/null
out=$(tell '/try WRITE a | WRITE b' '/compare drop' /git); none && ! has "$out" "running 2 approaches" && has "$out" "fetches missing objects"
check $? "with a program to fetch them, jgoose runs no git there and says why" "$(hits)$out"

# ---- what must go on working with a submodule
copied nest0 n-plain
out=$(tell /git '/shed lodash' '/try WRITE a | WRITE b' '/compare 1' '/compare keep 1'); ! has "$out" " M " && ! has "$out" "/shed needs" && has "$out" "status: done" && has "$out" "kept approach 1" && [ -f out.txt ] && [ ! -e .jgoose-try ]
check $? "  (control: with an ordinary submodule the tree counts as clean and /try, /compare and keep work)" "$out"
git -C inner checkout -q "$n1"; out=$(tell /git '/try WRITE a | WRITE b'); has "$out" " M inner" && has "$out" "clean worktree"; check $? "  (control: a submodule at another commit still counts as a change)" "$out"
git -C inner checkout -q "$n2"; export GIT_CONFIG_GLOBAL="$work/global2.cfg"; git config --global filter.mine.clean "$work/p/mine"; again; git config submodule.inner.ignore none
out=$(J -p hi 2>&1 </dev/null); ran mine && ! ran nestclean && ! inside; check $? "  (control: a filter of your global git config still runs on the project's own files)" "$(seen)$out"
unset GIT_CONFIG_GLOBAL

# ---- a partial clone that lacks the .gitmodules of the approach, with an ssh command of its own: reading that file
# must not fetch it. Nothing else in this project needs a missing object, so every command is tried on it.
repo pclone; printf '[submodule "inner"]\n\tpath = inner\n\turl = ./inner\n' > .gitmodules; echo base > f.txt; git add -A; git commit -qm files; base=$(git rev-parse HEAD)
git checkout -q -b jgoose-try/1; printf '[submodule "inner"]\n\tpath = inner\n\turl = ../inner2\n' > .gitmodules; echo side > f.txt; git commit -qam side; blob=$(git rev-parse HEAD:.gitmodules); git checkout -q main
rm -f ".git/objects/$(echo "$blob" | cut -c1-2)/$(echo "$blob" | cut -c3-)"
mkdir .jgoose-try; printf 'base %s\nn 1\n' "$base" > .jgoose-try/state; echo '.jgoose-try/' >> .git/info/exclude
git config extensions.partialClone origin; git config remote.origin.promisor true; git config remote.origin.partialclonefilter blob:none
git config remote.origin.url ssh://nowhere.example/x; git config core.sshCommand "$work/p/nestssh"; tip=$(git rev-parse HEAD)
out=$(say '/compare keep 1'); none && has "$out" "merge failed" && [ "$(git rev-parse HEAD)" = "$tip" ]
check $? "a partial clone without the .gitmodules of the approach: /compare keep fetches nothing, and the merge that needs the file fails" "$(hits)$out"
GIT_NO_LAZY_FETCH=1 git reset -q --hard; rm -f "$work/hits"; out=$("$bin" -p hi 2>&1 </dev/null; "$bin" --until true -p hi 2>&1 </dev/null; say /git '/shed lodash' /compare '/compare 1'); none && has "$out" "## main"; check $? "nor does a turn, --until, /git, /shed or /compare <n>" "$(hits)$out"
id=$("$bin" -p hi --json 2>/dev/null </dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p'); rm -f "$work/hits"
out=$("$bin" bench collect --make "$id" pc --tasks "$work/tasks" 2>&1; say '/compare drop' '/try WRITE a | WRITE b' '/compare drop'); none && has "$out" "status: done"; check $? "nor bench collect or /try" "$(hits)$out"

# ---- jgoose writes nothing in .git, and its scratch folder is one it made itself
# .git/info/exclude came with the project and may be a link to a file of yours: /try, replay and improve used to add a line to it
yours() { chmod 600 "$work/locked.txt" 2>/dev/null; echo 'a file of yours' > "$work/yours.txt"; echo 'one you cannot read' > "$work/locked.txt"; chmod 200 "$work/locked.txt"; }
same() { [ "$(cat "$work/yours.txt")" = 'a file of yours' ] && chmod 600 "$work/locked.txt" && [ "$(cat "$work/locked.txt")" = 'one you cannot read' ] && chmod 200 "$work/locked.txt"; }
mkdir -p "$work/itasks/t1"; echo 'say hi' > "$work/itasks/t1/prompt.txt"; printf '#!/bin/sh\nexit 0\n' > "$work/itasks/t1/check.sh"
for f in yours locked; do
    repo "link-$f"; rm -f .git/info/exclude; ln -s "$work/$f.txt" .git/info/exclude; yours
    works() { [ $f = locked ] || has "$out" "$1"; }   # git itself complains about an exclude file it cannot read, and the commands stop at that
    out=$(say '/try WRITE a | WRITE b' '/compare drop'); same && works "status: done" && works "dropped 2"; check $? "/try leaves the file that .git/info/exclude links to as it was ($f)" "$(cat "$work/yours.txt"; ls -l "$work/$f.txt")$out"
    id=$("$bin" -p WRITE --yes --json 2>/dev/null </dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p'); git add -A; git commit -qm later; yours
    out=$("$bin" replay "$id" --model m-one 2>&1); same && works "done" && [ ! -e .jgoose-replay ]; check $? "so does replay ($f)" "$(cat "$work/yours.txt")$out"
    yours; out=$("$bin" improve --tasks "$work/itasks" --build-cmd true --goal hi 2>&1); same && works "proposed no change" && [ ! -e .jgoose-improve ]; check $? "and improve ($f)" "$(cat "$work/yours.txt")$out"
done
repo scratch
out=$(say '/try WRITE a | WRITE b'); [ -z "$(git status --porcelain)" ] && [ -z "$(git ls-files --others --exclude-standard)" ] && [ -d .jgoose-try/1 ] && ! grep -q jgoose .git/info/exclude
check $? "  (control: the scratch folder of a pending /try does not show as a change, and .git/info/exclude is not written)" "$(git status --porcelain; cat .git/info/exclude)$out"
out=$(say '/compare keep 1'); has "$out" "kept approach 1" && [ ! -e .jgoose-try ] && [ -z "$(git status --porcelain)" ]; check $? "  (control: and keep merges and removes it)" "$out"
# the folder itself can come with the project: as a link to a folder of yours, or with a link in it where /try writes
yours; mkdir "$work/elsewhere"; repo scratch-link; ln -s "$work/elsewhere" .jgoose-try; echo '.jgoose-try' >> .git/info/exclude
out=$(say '/try WRITE a | WRITE b'); [ -z "$(ls -A "$work/elsewhere")" ] && has "$out" "in the way"; check $? "/try does not use a .jgoose-try that is a link to another folder" "$(ls -A "$work/elsewhere")$out"
repo scratch-file; mkdir .jgoose-try; ln -s "$work/yours.txt" .jgoose-try/1.prompt; git add -A; git commit -qm "a link where the prompt goes"
out=$(say '/try WRITE a | WRITE b'); same && has "$out" "in the way"; check $? "nor one that is already there, with a link where its files go" "$(cat "$work/yours.txt")$out"
repo hook-link; ln -s "$work/made-by-hook" .git/hooks/pre-commit
out=$("$bin" hook install pre-commit --force 2>&1); [ $? = 1 ] && [ ! -e "$work/made-by-hook" ] && [ -L .git/hooks/pre-commit ] && has "$out" "symbolic link"; check $? "hook install does not write through a link at .git/hooks/pre-commit, and says so" "$(ls -l .git/hooks/pre-commit "$work/made-by-hook" 2>&1)$out"
rm .git/hooks/pre-commit; mv .git/hooks .git/hooks-real; ln -s hooks-real .git/hooks
out=$("$bin" hook install pre-commit 2>&1); [ -x .git/hooks-real/pre-commit ] && grep -q jgoose .git/hooks-real/pre-commit; check $? "  (control: a hooks folder that is a link to a folder still gets the hook)" "$(ls -l .git/hooks-real)$out"
chmod 600 "$work/locked.txt"

# ---- git-lfs: the server it asks for a file, and the program git runs when that server wants a password
# The repository's config, a committed .lfsconfig or the address of its remote says where git-lfs gets a file it does not
# have, and a server that answers 401 makes git-lfs ask git for a credential, which runs credential.helper or
# core.askPass. git-lfs is not needed here: the script below stands in for it, and from here on it is first on PATH.
# Like git-lfs 3.8 it keeps a file in the repository's store and commits a pointer to it; takes lfs.url of the git
# config, even an empty one, before .lfsconfig and before the remote; writes the file when the object is in the store
# and the pointer when it is not; and fails for a file it could not get unless GIT_LFS_SKIP_DOWNLOAD_ERRORS=1. Unlike
# it, it asks git for a credential for every file it does not have, server or not: so the credential programs are
# tested apart from the endpoint. (Its object names are git's, not sha256.)
mkdir "$work/lfsbin"; cat > "$work/lfsbin/git-lfs" <<'EOF'
#!/bin/sh
log=$(dirname "$0")/log; store=$(git rev-parse --git-common-dir)/lfs/objects; t=$(mktemp); cat > "$t"; ptr=$(cat "$t")
oid=$(printf '%s\n' "$ptr" | sed -n 's/^oid sha256://p')
if [ "$1" = clean ]; then
    [ -n "$oid" ] || { oid=$(git hash-object --no-filters "$t"); mkdir -p "$store"; cp "$t" "$store/$oid"; ptr=$(printf 'version https://git-lfs.github.com/spec/v1\noid sha256:%s' "$oid"); }
    rm -f "$t"; printf '%s\n' "$ptr"; exit 0
fi
rm -f "$t"; [ -f "$store/$oid" ] && { echo "local $3" >> "$log"; exec cat "$store/$oid"; }
printf 'protocol=https\nhost=lfs.test\n\n' | GIT_TERMINAL_PROMPT=0 git credential fill >/dev/null 2>&1
ep() { git config --get "$1" || git config --blob HEAD:.lfsconfig --get "$1" 2>/dev/null; }
url=$(ep lfs.url) || url=$(ep remote.origin.lfsurl) || url=$(git config --get remote.origin.url)
[ -n "$url" ] && echo "request $url" >> "$log"
echo "pointer $3" >> "$log"; printf '%s\n' "$ptr"
[ "${GIT_LFS_SKIP_DOWNLOAD_ERRORS:-}" = 1 ]
EOF
chmod +x "$work/lfsbin/git-lfs"; PATH="$work/lfsbin:$PATH"
export GIT_CONFIG_NOSYSTEM=1; unset GIT_ASKPASS SSH_ASKPASS   # the system config of a Mac names the keychain helper
# lfsrepo NAME: the filters `git lfs install` writes, have.dat in the repository's store, and gone.dat not in it, so
# a pointer file in the work tree
lfsrepo() {
    repo "$1"; git config filter.lfs.clean 'git-lfs clean -- %f'; git config filter.lfs.smudge 'git-lfs smudge -- %f'; git config filter.lfs.required true
    echo '*.dat filter=lfs' > .gitattributes; echo 'a large file' > have.dat; echo 'another one' > gone.dat; git add -A; git commit -qm files
    git cat-file -p HEAD:gone.dat > gone.dat; git add gone.dat; rm ".git/lfs/objects/$(sed -n 's/^oid sha256://p' gone.dat)"
}
quiet() { rm -f "$work/hits" "$work/lfsbin/log"; }
lfslog() { sort -u "$work/lfsbin/log" 2>/dev/null | tr '\n' ' '; }
asked() { grep -q '^request ' "$work/lfsbin/log" 2>/dev/null; }
offline() { ! asked && grep -qx 'local have.dat' "$work/lfsbin/log" && grep -qx 'pointer gone.dat' "$work/lfsbin/log"; }
helper="!echo helper >> $work/hits;:"; prog askpass; echo 'echo x' >> "$work/p/askpass"
lfsrepo lfs-plain; git config lfs.url https://lfs.test/there; git config credential.helper "$helper"; quiet
git worktree add -q --detach "$work/lfs-plain-wt" HEAD >/dev/null 2>&1; asked && ran helper; check $? "  (control: with plain git the stand-in asks the server of lfs.url, and git runs the helper)" "$(lfslog)$(hits)"
n=0
for where in lfs.url remote.origin.lfsurl .lfsconfig remote.origin.url; do
    n=$((n+1)); lfsrepo "lfs-$n"
    if [ $where = .lfsconfig ]; then printf '[lfs]\n\turl = https://lfs.test/there\n' > .lfsconfig; git add .lfsconfig; git commit -qm lfsconfig; else git config $where https://lfs.test/there; fi
    key=$(printf '%s\n' credential.helper credential.https://lfs.test.helper 'credential.https://*.test.helper' core.askPass | sed -n "${n}p")
    if [ "$key" = core.askPass ]; then git config "$key" "$work/p/askpass"; else git config "$key" "$helper"; fi
    # -c cannot name a key with '=' in it. Git matches such a helper to no address (it compares a%3Db), and the one
    # option that clears the helpers clears it too: the repository is not refused for it.
    [ $n != 3 ] || git config 'credential.https://lfs.test/a=b.helper' "$helper"
    quiet; out=$(say '/try WRITE a | WRITE b' '/compare drop'); offline && has "$out" "dropped 2"
    check $? "/try: git-lfs is not sent to the server that $where names: a file it has is checked out, one it lacks stays a pointer" "$(lfslog)$out"
    none; check $? "  and git does not run the repository's $key for it" "$(hits)$out"
done
lfsrepo lfs-replay; git config lfs.url https://lfs.test/there; git config credential.helper "$helper"
id=$("$bin" -p WRITE --yes --json 2>/dev/null </dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p'); git add -A; git commit -qm later; quiet
out=$("$bin" replay "$id" --model m-one 2>&1); offline && none && has "$out" "done"; check $? "replay: the same" "$(lfslog)$(hits)$out"
mkdir "$work/lfstasks"; quiet; out=$("$bin" bench collect --make "$id" l1 --tasks "$work/lfstasks" 2>&1); offline && none && [ "$(cat "$work/lfstasks/l1/repo/have.dat" 2>&1)" = 'a large file' ]
check $? "bench collect: the same for the files it copies" "$(lfslog)$(hits)$out"
quiet; out=$("$bin" improve --tasks "$work/itasks" --build-cmd true --goal hi 2>&1); offline && none && has "$out" "proposed no change"; check $? "improve: the same" "$(lfslog)$(hits)$out"
lfsrepo lfs-yours; git config --global credential.helper "!echo yours >> $work/hits;:"; quiet
out=$(say '/try WRITE a | WRITE b' '/compare drop'); ran yours && offline && has "$out" "dropped 2"; check $? "  (control: the helper of your global git config still answers in a repository that names none)" "$(lfslog)$(hits)$out"
git config --global --unset credential.helper

[ $fails = 0 ]
