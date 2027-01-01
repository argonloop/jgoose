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
// no fsmonitor, no hooks, no look into submodules (each has a config of its own), and an empty command in place of every
// program that the repository's own config names. Git runs nothing for an empty command: a filter is skipped (and the
// command fails when the filter is `required`), a merge driver leaves a conflict, signing fails. The user's global and
// system config count as before. A diff also needs --no-ext-diff --no-textconv, a merge and a push --no-verify.
// Where the programs cannot be listed for sure (REFUSED below), git gets an option it rejects, and runs nothing at all.
let SAFE = " -c core.fsmonitor=false -c core.hooksPath=/dev/null -c diff.ignoreSubmodules=dirty";
// The keys that name a program for something jgoose asks git to do, and the ones that say where else to look.
let PROGRAMS = "'^(filter[.].*[.](clean|smudge|process)|merge[.].*[.]driver|diff[.](external|.*[.](textconv|command))|gpg[.](program|.*[.](program|defaultkeycommand))|core[.]alternaterefscommand|lfs[.](extension|customtransfer)[.].*|extensions[.]worktreeconfig|includeif[.].*[.]path)$'";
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
    // Reading the config runs nothing. --local is the repository's config with the files it includes; a worktree's own
    // config is one more file, read when the repository turns that on.
    let list = str(" --includes -z --get-regexp ", PROGRAMS, " 2>/dev/null");
    var o: u8[>..] = [];
    sys::run(str(sys::GIT, sel, " config --local", list), cwd, 10000, o);
    if find(o, "extensions.worktreeconfig") >= 0 { sys::run(str(sys::GIT, sel, " config --worktree", list), cwd, 10000, o); }
    var ext = false;
    each_split(o, 0) { if starts_with(it, "lfs.") { ext = true; } };
    var a: u8[>..] = [];
    each_split(o, 0) {
        let key, val, _f = split_once(it, '\n');
        guard key.len > 0 && !starts_with(key, "lfs.") && !starts_with(key, "extensions.");
        guard ext || !starts_with(key, "filter.") || !plain_lfs(val);
        // A conditional include can hold for the worktree or branch a command ends up in and not for this one, so what
        // it brings is not in this list. And -c cuts at the first '=', so it cannot name a key that has one.
        var q: u8[>..] = [];
        if starts_with(key, "includeif.") || find(key, "=") >= 0 { q.append(REFUSED); }
        else { q.append(" -c "); mcprpc::shell_quote(q, str(key, "=")); }
        if find(a, q) < 0 { a.append(q); }
    };
    if ext { a.append(" -c filter.lfs.clean= -c filter.lfs.smudge= -c filter.lfs.process="); }   // wherever it is installed
    known.append(at); known.push(0); known.append(a); known.push(0);
    out.append(a);
}

// For the message of a git command that failed in cwd: says so when cmd() took a program away from it.
fn why(cwd: const u8[:], out: u8[>..]&) {
    var a: u8[>..] = []; overrides("", cwd, a);
    if find(a, REFUSED) >= 0 { out.append("\n(jgoose runs no git command in this repository: its own git config has a conditional include (includeIf) or a program under a name with '=' in it, so the programs it names cannot be switched off.)"); }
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
