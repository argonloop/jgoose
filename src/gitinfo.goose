// What git knows about a directory, read from the .git files instead of spawning git (a spawn costs ~9 ms
// each; a headless turn used to spawn git three times). Handles the common layouts: .git file or directory,
// worktrees (commondir), refs packed in packed-refs, and both branch and detached HEAD.
// OWNER: coordinator. Signatures are used by agent_memory.goose, meta.goose and proof.goose.
namespace gitinfo;
import std;
import os;
import src.sys;
import src.mcp_rpc;

// ---- running git ----
// The .git of a project that arrived as an archive or a copied folder was written by someone else, and .git/config and
// .git/hooks name programs that git runs by itself. So every git that jgoose runs in a project starts with cmd():
// no fsmonitor, no hooks, and an empty command in place of every program that the repository's own config names. Git
// runs nothing for an empty command: a filter is skipped (and the command fails when the filter is `required`), a merge
// driver leaves a conflict, signing fails. The user's global and system config count as before. A diff also needs
// --no-ext-diff --no-textconv (DIFF below has them), a merge and a push --no-verify.
// Where the programs cannot be listed for sure (REFUSED below), git gets an option it rejects, and runs nothing at all.
//
// A submodule, or any repository inside the project, has a config of its own that is never listed here, so no git may
// start in one. Git does that for a status or a diff of the work tree (and the submodule's own `ignore` key beats
// diff.ignoreSubmodules: only the option after the subcommand wins, so use STATUS and DIFF), for `add` of a tracked
// submodule (use add_all; `commit -a` obeys diff.ignoreSubmodules, which is set here), when it recurses (off here and
// with --no-recurse-submodules on a fetch and a push), for
// `diff.submodule=diff` (DIFF) and for a merge (give it modules()). It also fetches a missing object by itself in a
// repository that says it is a partial clone, with the transport programs of that config: sys::GIT, the start of every
// git there is, turns that off in the environment, which no config can take back.
// git-lfs is the user's own program, so a repository may keep its plain filter commands (LFS below). But for a file
// that is not in the repository's store it asks a server, and the repository says which: lfs.url, remote.<name>.lfsurl,
// a committed .lfsconfig, the address of a remote. A server that answers 401 makes it ask git for a credential, which
// runs credential.helper or core.askPass. So SAFE gives it an empty lfs.url: that one is looked at first, the command
// line has the last word on it, and no url.<base>.insteadOf can rewrite nothing into an address (a dead address it
// can: `file:` starts the transfer program of git-lfs, a host name is looked up and goes to http.proxy). git-lfs then
// writes a file it has and fails for one it lacks, and with GIT_LFS_SKIP_DOWNLOAD_ERRORS (sys::GIT) that failure
// leaves the pointer file and the checkout goes on: `git lfs pull` gets it. The credential programs of the
// repository's config are emptied as well (PROGRAMS), for whatever else asks git for a password.
// Two places run sys::GIT as it is, and both only read config files, which runs nothing: own_config(), on which
// everything else here is built, and `jgoose hook install`, which asks where the hooks folder is (cmd() turns that
// folder off). Any other git goes through cmd() or cmd_in().
// What stays: for an entry of a submodule that is checked out, git reads its HEAD, and for that the repository format
// in its config file, inside the same process. No option stops that, and nothing named there is run.
let SAFE = " -c core.fsmonitor=false -c core.hooksPath=/dev/null -c diff.ignoreSubmodules=dirty -c submodule.recurse=false -c protocol.ext.allow=never -c lfs.url=";
// `dirty`: a submodule at another commit than the recorded one still counts as a change, what is in it does not.
let STATUS = "status --ignore-submodules=dirty ";
let DIFF = "diff --no-ext-diff --no-textconv --ignore-submodules=dirty --submodule=short ";
// The keys that name a program for something jgoose asks git to do, and the ones that say where else to look.
let PROGRAMS = "'^(filter[.].*[.](clean|smudge|process)|merge[.].*[.]driver|diff[.](external|.*[.](textconv|command))|gpg[.](program|.*[.](program|defaultkeycommand))|core[.](alternaterefscommand|sshcommand|gitproxy|askpass)|credential[.](.*[.])?helper|lfs[.](extension|customtransfer)[.].*|extensions[.](worktreeconfig|partialclone)|includeif[.].*[.]path|submodule[.].*[.]ignore|remote[.].*[.](promisor|uploadpack))$'";
let REFUSED = " -c '='";
// The filter commands `git lfs install` writes. They run the user's git-lfs, so a repository's config may keep them,
// unless it also names a program for git-lfs to run (lfs.extension.*, lfs.customtransfer.*).
let LFS = ["git-lfs clean -- %f", "git-lfs smudge -- %f", "git-lfs smudge --skip -- %f", "git-lfs filter-process", "git-lfs filter-process --skip"];
fn plain_lfs(cmd: const u8[:]) -> bool {
    for l in LFS { if cmd == l { return true; } }
    return false;
}

var known: u8[>..] = [];   // "<where>\0<options>\0" for every place asked about since forget()
// Call after something ran that jgoose did not watch (the commands of a turn, a child run, a check): it may have
// changed the repository's config, so the next git command reads it again.
fn forget() { known.clear(); }

// The entries of the repository's own config whose key matches re (which has to take extensions.worktreeconfig too),
// as `git config -z` prints them. Reading the config runs nothing. --local is the repository's config with the files it
// includes; a worktree's own config is one more file, read when the repository turns that on.
fn own_config(sel: const u8[:], cwd: const u8[:], re: const u8[:], o: u8[>..]&) {
    let list = str(" --includes -z --get-regexp ", re, " 2>/dev/null");
    sys::run(str(sys::GIT, sel, " config --local", list), cwd, 10000, o);
    if find(o, "extensions.worktreeconfig") >= 0 { sys::run(str(sys::GIT, sel, " config --worktree", list), cwd, 10000, o); }
}

// True when the repository's own config rewrites addresses (url.<base>.insteadOf, pushInsteadOf: an empty one matches
// every address). A push or a fetch would then go to another host than the one that was named. The keys are lists, and
// the command line can only add to one, so the answer for a command that names a host is not to run. The rules of the
// user's global config are the user's own and stay.
fn rewrites(cwd: const u8[:]) -> bool {
    var o: u8[>..] = []; own_config("", cwd, "'^(url[.].*[.](insteadof|pushinsteadof)|extensions[.]worktreeconfig)$'", o);
    var any = false;
    each_split(o, 0) { if starts_with(it, "url.") { any = true; } };
    return any;
}

// The -c options that empty the programs in the config of the repository that `git <sel>` finds from cwd.
fn overrides(sel: const u8[:], cwd: const u8[:], out: u8[>..]&) {
    let at = str(cwd, "\n", sel);
    var n = 0; var mine = false; var found = false;
    each_split(known, 0) {
        n++;
        if n % 2 == 1 { mine = !found && it == at; }
        else if mine { out.append(it); found = true; mine = false; }
    };
    guard !found else { return; }
    var o: u8[>..] = []; own_config(sel, cwd, PROGRAMS, o);
    var ext = false; var partial = false; var fetcher = false;
    each_split(o, 0) { if starts_with(it, "lfs.") { ext = true; } };
    var a: u8[>..] = [];
    each_split(o, 0) {
        let key, val, _f = split_once(it, '\n');
        guard key.len > 0 && !starts_with(key, "lfs.") && key != "extensions.worktreeconfig";
        if key == "extensions.partialclone" || (starts_with(key, "remote.") && ends_with(key, ".promisor")) { partial = true; }
        // the first value of these counts, so the command line cannot take them back
        if key == "core.gitproxy" || (starts_with(key, "remote.") && ends_with(key, ".uploadpack")) { fetcher = true; }
        guard key != "extensions.partialclone" && key != "core.gitproxy" && !starts_with(key, "remote.");
        guard ext || !starts_with(key, "filter.") || !plain_lfs(val);
        // A conditional include can hold for the worktree or branch a command ends up in and not for this one, so what
        // it brings is not in this list. And -c cuts at the first '=', so it cannot name a key that has one.
        var q: u8[>..] = [];
        // The helpers are one list, for every address, and an empty entry clears it: the user's own helpers go with it.
        if starts_with(key, "credential.") { q.append(" -c credential.helper="); }
        else if starts_with(key, "includeif.") || find(key, "=") >= 0 { q.append(REFUSED); }
        else { q.append(" -c "); mcprpc::shell_quote(q, str(key, if starts_with(key, "submodule.") { "=dirty" } else { "=" })); }
        if find(a, q) < 0 { a.append(q); }
    };
    if ext { a.append(" -c filter.lfs.clean= -c filter.lfs.smudge= -c filter.lfs.process="); }   // wherever it is installed
    // A git older than 2.44 does not know GIT_NO_LAZY_FETCH and would fetch a missing object with these programs.
    if partial && fetcher && find(a, REFUSED) < 0 { a.append(REFUSED); }
    known.append(at); known.push(0); known.append(a); known.push(0);
    out.append(a);
}

// For the message of a git command that failed in cwd: says so when cmd() took a program away from it.
fn why(cwd: const u8[:], out: u8[>..]&) {
    var a: u8[>..] = []; overrides("", cwd, a);
    if find(a, REFUSED) >= 0 { out.append("\n(jgoose runs no git command in this repository: its own git config has a conditional include (includeIf), a name with '=' in it, or a program that fetches missing objects, so the programs it names cannot be switched off.)"); }
    else if a.len > 0 { out.append("\n(jgoose does not run the programs that this repository's own git config names, such as filters, merge drivers and signing programs. To use them, set them in your global git config.)"); }
}

// "env ... git -c ... " for the repository of cwd; the subcommand follows.
fn cmd(cwd: const u8[:]) -> u8[>..] {
    var c: u8[>..] = []; c.append(sys::GIT); c.append(SAFE); overrides("", cwd, c); c.push(' ');
    return c;
}
// The same for a worktree whose files nobody looked at: names its git dir instead of trusting the .git file in there.
fn cmd_in(gd: const u8[:], wt: const u8[:]) -> u8[>..] {
    var sel: u8[>..] = [];
    sel.append(" --git-dir="); mcprpc::shell_quote(sel, gd); sel.append(" --work-tree="); mcprpc::shell_quote(sel, wt);
    var c: u8[>..] = []; c.append(sys::GIT); c.append(SAFE); overrides(sel, wt, c); c.append(sel); c.push(' ');
    return c;
}

// The shell command that stages every change, for g = cmd() or cmd_in(). `git add -A` is not it: for a submodule that
// is checked out at the recorded commit, add starts `git status` in it, whatever the config says. Naming the changed
// paths keeps add away from that entry: ls-files compares a submodule inside its own process and lists it only when it
// is at another commit, and then add takes the new commit without a look inside. The names are taken as they are.
fn add_all(g: const u8[:]) -> u8[>..] {
    return str("f=$(mktemp) && { ", g, "ls-files -o -m -d --exclude-standard -z > \"$f\" && ", g, "--literal-pathspecs add --pathspec-file-nul --pathspec-from-file=\"$f\"; r=$?; rm -f \"$f\"; [ $r = 0 ]; }");
}

// The options for a merge of rev in cwd, to go before `merge`. A merge saves the work tree with `git stash create`, which
// has no --ignore-submodules, and there a submodule's own `ignore` counts. overrides() has the ones of the repository's
// config; the key can also stand in .gitmodules, under a name that only .gitmodules knows. Git reads that file from the
// work tree, else from the index, else from HEAD, and the merge brings the one of rev: every name in any of them.
fn modules(cwd: const u8[:], rev: const u8[:], out: u8[>..]&) {
    let list = " -z --name-only --get-regexp '^submodule[.].*[.]ignore$'";
    let g = cmd(cwd);   // reading a blob is reading an object, which a partial clone would fetch
    var c: u8[>..] = []; c.append(str("{ t=$(", g, "rev-parse --show-toplevel) && ", g, "config -f \"$t/.gitmodules\"", list));
    for b in [":", "HEAD:"] { c.append(str("; ", g, "config --blob ", b, ".gitmodules", list)); }
    c.append(str("; ", g, "config --blob ")); mcprpc::shell_quote(c, str(rev, ":.gitmodules")); c.append(list);
    c.append("; } 2>/dev/null");
    var o: u8[>..] = [];
    sys::run(c, cwd, 10000, o);
    each_split(o, 0) {
        guard it.len > 0;
        var q: u8[>..] = [];
        if find(it, "=") >= 0 { q.append("-c '='"); } else { q.append("-c "); mcprpc::shell_quote(q, str(it, "=dirty")); }
        q.push(' ');
        if find(out, q) < 0 { out.append(q); }
    };
}

// A full commit id. The refs and the /try state file come with the project and the id goes into shell commands:
// nothing but hex may pass.
fn is_commit(s: const u8[:]) -> bool {
    guard s.len == 40 || s.len == 64 else { return false; }
    for c in s { guard ascii::hex_value(c) >= 0 else { return false; } }
    return true;
}
// A ref that stays below the git dir: "refs/..." with no empty, "." or ".." part.
fn plain_ref(ref: const u8[:]) -> bool {
    guard starts_with(ref, "refs/") else { return false; }
    var ok = true;
    each_split(ref, '/') { if it.len == 0 || it == "." || it == ".." { ok = false; } };
    return ok;
}

// Absolute, symlinks resolved where the path exists.
fn real_abs(path: const u8[:], out: u8[>..]&) {
    var r: u8[>..] = [];
    if sys::realpath(path, r) && r.len > 0 { out.append(r); return; }
    out.append(path);
}

fn dir_of(path: const u8[:], out: u8[>..]&) {
    let k = rfind(path, "/");
    if k <= 0 { out.push('/'); return; }
    out.append(path[..k]);
}

fn parent(out: u8[>..]&) {
    var t: u8[>..] = [];
    t.append(out);
    while t.len > 1 && t[t.len - 1] == '/' { t.pop(); }
    let k = rfind(t, "/");
    out.clear();
    if k <= 0 { out.push('/'); } else { out.append(t[..k]); }
}

// Reads a file and trims it; false if it is missing or empty.
fn read_trim(path: const u8[:], out: u8[>..]&) -> bool {
    var t: u8[>..] = [];
    guard ::read_file(path, t) else { return false; }
    let v = trim(t);
    if v.len == 0 { return false; }
    out.append(v);
    return true;
}

// The .git directory (or file) at `dir`: "dir/.git" if it exists.
fn dot_git(dir: const u8[:], out: u8[>..]&) -> bool {
    var p: u8[>..] = []; p.append(dir); p.push('/'); p.append(".git");
    if ::is_dir(p) || ::file_exists(p) { out.append(p); return true; }
    return false;
}

// Resolves the gitdir and the common dir for the .git entry at `dot`.
// gitdir is where HEAD lives; common is where refs/ and packed-refs live (the same, except in a worktree,
// where .git is a file "gitdir: <path>" and the gitdir has a `commondir` file).
fn resolve_dirs(dot: const u8[:], gitdir: u8[>..]&, common: u8[>..]&) -> bool {
    var gd: u8[>..] = [];
    if ::is_dir(dot) {
        real_abs(dot, gd);
    } else {
        var t: u8[>..] = [];
        guard ::read_file(dot, t) else { return false; }
        let line = trim(t);
        guard starts_with(line, "gitdir:") else { return false; }
        var p: u8[>..] = []; p.append(trim(line[7..]));
        if p.len == 0 { return false; }
        if p[0] != '/' { var base: u8[>..] = []; dir_of(dot, base); p.clear(); p.append(base); p.push('/'); p.append(trim(line[7..])); }
        real_abs(p, gd);
    }
    gitdir.append(gd);
    // commondir, one level up for a worktree
    var cdp: u8[>..] = []; cdp.append(gd); cdp.append("/commondir");
    var cd:  u8[>..] = [];
    if read_trim(cdp, cd) {
        if cd[0] == '/' { real_abs(cd, common); }
        else { var np: u8[>..] = []; np.append(gd); np.push('/'); np.append(cd); real_abs(np, common); }
    } else { common.append(gd); }
    return true;
}

// Walks up from cwd to the nearest directory holding .git. Fills root (the worktree top), gitdir and common.
// False when not inside a git worktree.
fn repo_of(cwd: const u8[:], root: u8[>..]&, gitdir: u8[>..]&, common: u8[>..]&) -> bool {
    var d: u8[>..] = [];
    real_abs(cwd, d);
    if d.len == 0 { return false; }
    loop {
        var dot: u8[>..] = [];
        if dot_git(d, dot) {
            var gd: u8[>..] = []; var cm: u8[>..] = [];
            guard resolve_dirs(dot, gd, cm) else { return false; }
            root.append(d); gitdir.append(gd); common.append(cm);
            return true;
        }
        if d.len <= 1 { return false; }
        parent(d);
    }
}

// The worktree root of the repository containing cwd, or "" when there is none.
fn toplevel(cwd: const u8[:], out: u8[>..]&) {
    var gd: u8[>..] = []; var cm: u8[>..] = [];
    repo_of(cwd, out, gd, cm);
}

// The branch name HEAD points at (refs/heads/<name> -> <name>), or "" when HEAD is detached or missing.
fn branch_of(cwd: const u8[:], out: u8[>..]&) {
    var gd:   u8[>..] = []; var cm: u8[>..] = [];
    var root: u8[>..] = [];
    guard repo_of(cwd, root, gd, cm) else { return; }
    var head: u8[>..] = [];
    if !read_trim(str(gd, "/HEAD"), head) { return; }
    guard starts_with(head, "ref: ") else { return; }   // detached: a raw hash, no branch
    let ref = trim(head[5..]);
    guard starts_with(ref, "refs/heads/") else { return; }
    out.append(ref[11..]);
}

// The commit HEAD names, or "" (unborn branch / not a repo).
fn head_of(cwd: const u8[:], out: u8[>..]&) {
    var gd:   u8[>..] = []; var cm: u8[>..] = [];
    var root: u8[>..] = [];
    guard repo_of(cwd, root, gd, cm) else { return; }
    var head: u8[>..] = [];
    if !read_trim(str(gd, "/HEAD"), head) { return; }
    guard starts_with(head, "ref: ") else { if is_commit(head) { out.append(head); } return; }
    let ref = trim(head[5..]);
    guard plain_ref(ref) else { return; }   // HEAD must not name a file of the project
    // loose ref
    var id: u8[>..] = [];
    if read_trim(str(cm, "/", ref), id) { if is_commit(id) { out.append(id); } return; }
    // packed-refs: "<hash> <ref>" per line, "# pack-refs" header lines skipped
    var pr: u8[>..] = [];
    guard ::read_file(str(cm, "/packed-refs"), pr) else { return; }
    each_split(pr, '\n') { line =>
        if line.len > 41 && line[0] != '#' && line[0] != '^' {
            let sp = find(line, " ");
            if sp > 0 && line[sp + 1..] == ref && is_commit(line[..sp]) {
                out.clear(); out.append(line[..sp]);
            }
        }
    };
}
