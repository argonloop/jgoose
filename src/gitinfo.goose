// What git knows about a directory, read from the .git files instead of spawning git (a spawn costs ~9 ms
// each; a headless turn used to spawn git three times). Handles the common layouts: .git file or directory,
// worktrees (commondir), refs packed in packed-refs, and both branch and detached HEAD.
// OWNER: coordinator. Signatures are used by agent_memory.goose, meta.goose and proof.goose.
namespace gitinfo;
import std;
import os;
import src.sys;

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
    var ref: u8[>..] = [];
    if starts_with(head, "ref: ") { ref.append(trim(head[5..])); }
    else {
        guard head.len == 40 || head.len == 64 else { return; }
        for c in head { if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) { return; } }
        out.append(head);
        return;
    }
    // loose ref
    var rp: u8[>..] = []; rp.append(cm); rp.push('/'); rp.append(ref);
    guard !read_trim(rp, out) else { return; }
    // packed-refs: "<hash> <ref>" per line, "# pack-refs" header lines skipped
    var pr: u8[>..] = [];
    guard ::read_file(str(cm, "/packed-refs"), pr) else { return; }
    each_split(pr, '\n') { line =>
        if line.len > 41 && line[0] != '#' && line[0] != '^' {
            let sp = find(line, " ");
            if sp > 0 && line[sp + 1..] == ref {
                out.clear(); out.append(line[..sp]);
            }
        }
    };
}
