// Path resolution and write confinement for file tools. OWNER: tools lane.
namespace tpath;
import std;
import os;
import src.types;
import src.sys;
import src.gitinfo;

// Lexically normalizes an absolute path: collapses "//", "." and "..". Appends to out.
fn norm(p: const u8[:], out: u8[>..]&) {
    let start = out.len;
    each_split(p, '/') { seg =>
        if seg.len == 0 || seg == "." {}
        else if seg == ".." {
            let k = rfind(out[start..], "/");
            if k >= 0 { out.resize(start + k, 0); }
        } else { out.push('/'); out.append(seg); }
    };
    if out.len == start { out.push('/'); }
}

// Joins p onto cwd (handles absolute and ~), then normalizes lexically.
fn resolve(cwd: const u8[:], p: const u8[:], out: u8[>..]&) {
    var raw: u8[>..] = [];
    if p.len > 0 && p[0] == '/' { raw.append(p); }
    else if p.len > 0 && p[0] == '~' && (p.len == 1 || p[1] == '/') {
        var h: u8[>..] = []; ::env("HOME", h); raw.append(h); raw.push('/'); raw.append(p[1..]);
    } else { raw.append(cwd); raw.push('/'); raw.append(p); }
    norm(raw, out);
}

// Physical path of an existing path (symlinks resolved).
fn real_existing(p: const u8[:], out: u8[>..]&) -> bool {
    var r: u8[>..] = [];
    if !sys::realpath(p, r) || r.len == 0 || r[0] != '/' { return false; }
    out.append(r);
    return true;
}

// Canonical form of an absolute normalized path: realpath of the deepest existing ancestor
// (or the path itself) plus the not-yet-existing remainder.
// False if a symlink on the way cannot be resolved (e.g. dangling).
fn canon(p: const u8[:], out: u8[>..]&) -> bool {
    var cut = p.len;
    loop {
        let here = p[..cut];
        let exists = cut == 0 || ::is_dir(here) || ::file_exists(here) || is_link(here);
        if exists {
            var r: u8[>..] = [];
            if cut > 0 && real_existing(here, r) { out.append(r); }
            else if cut > 0 { return false; }
            if cut < p.len {
                if out.len == 0 || out[out.len - 1] != '/' { out.push('/'); }
                out.append(p[cut + 1..]);
            }
            if out.len == 0 { out.push('/'); }
            return true;
        }
        let k = rfind(here, "/");
        if k < 0 { cut = 0; } else { cut = k; }
    }
}

// True if p names a directory entry even though it does not resolve (e.g. a dangling symlink).
fn is_link(p: const u8[:]) -> bool {
    let k = rfind(p, "/");
    if k < 0 { return false; }
    var names: u8[>..] = [];
    if !::list_dir(if k == 0 { "/" } else { p[..k] }, names) { return false; }
    var hit = false;
    each_split(names, '\n') { if it == p[k + 1..] { hit = true; } };
    return hit;
}

fn under(p: const u8[:], dir: const u8[:]) -> bool {
    if dir == "/" { return true; }
    if p == dir { return true; }
    return p.len > dir.len && starts_with(p, dir) && p[dir.len] == '/';
}

// True if p (absolute, normalized) really lies in the working directory. out gets the physical path, or p when a
// symlink on the way cannot be resolved (then it does not count as inside).
fn inside_cwd(cfg: const jc::Config&, p: const u8[:], out: u8[>..]&) -> bool {
    var cw0: u8[>..] = []; norm(cfg.cwd, cw0);
    var cw:  u8[>..] = [];
    var cp:  u8[>..] = [];
    if !canon(p, cp) { out.append(p); return false; }
    out.append(cp);
    return canon(cw0, cw) && under(cp, cw);
}

// under(), with letters compared whatever their case: a volume may ignore it, and then two spellings are one file.
// On a volume that does not, a name that differs only in case is refused along with it, which is no loss.
fn under_any_case(p: const u8[:], dir: const u8[:]) -> bool {
    if dir == "/" { return true; }
    guard p.len == dir.len || (p.len > dir.len && p[dir.len] == '/') else { return false; }
    for i in 0..dir.len {
        let a = p[i]; let b = dir[i];
        if (if a >= 'A' && a <= 'Z' { a + 32 } else { a }) != (if b >= 'A' && b <= 'Z' { b + 32 } else { b }) { return false; }
    }
    return true;
}

// The physical spelling of p (absolute, normalized) as far as it exists. What is not there, or lies behind a link
// that leads nowhere, keeps its name. For a place that jgoose or git reads: this is the file a read of p ends at.
// known: that many leading bytes of p are a folder that is there and physical already, and are not looked up again.
fn physical(p: const u8[:], known: i64, out: u8[>..]&) {
    var cut = p.len;
    while cut > known && !real_existing(p[..cut], out) { cut = rfind(p[..cut], "/"); }
    if cut <= known { out.append(p[..known]); cut = known; }
    if out == "/" && cut < p.len && p[cut] == '/' { out.clear(); }
    out.append(p[cut..]);
}

// The files of .jgoose that are the project's own jgoose configuration, beside .mcp.json: hooks and MCP servers,
// which run once the user has trusted their content.
let CONFIG_IN_JGOOSE = ["/hooks.json", "/mcp.json"];
// True if cp (physical) is one of them, in the project at cw (physical): the file jgoose would read, whatever name,
// link or letter case leads to it (.jgoose can be a link to an ordinary folder), also where it does not exist yet.
fn project_config(cp: const u8[:], cw: const u8[:]) -> bool {
    var mn: u8[>..] = []; norm(str(cw, "/.mcp.json"), mn);
    var mp: u8[>..] = []; physical(mn, cw.len, mp);
    if mp.len == cp.len && under_any_case(cp, mp) { return true; }
    var dn: u8[>..] = []; norm(str(cw, "/.jgoose"), dn);
    var dj: u8[>..] = []; physical(dn, cw.len, dj);
    let there = ::is_dir(dj);
    var hit = false;
    for name in CONFIG_IN_JGOOSE {
        var pc: u8[>..] = [];
        if there { physical(str(dj, name), dj.len, pc); } else { pc.append(dj); pc.append(name); }
        if pc.len == cp.len && under_any_case(cp, pc) { hit = true; }
    }
    return hit;
}

// True if a component of p is ".git" in any letter case (macOS file systems ignore case).
fn in_git_dir(p: const u8[:]) -> bool {
    var hit = false;
    each_split(p, '/') { s =>
        if s.len == 4 && s[0] == '.' && (s[1] | 32) == 'g' && (s[2] | 32) == 'i' && (s[3] | 32) == 't' { hit = true; }
    };
    return hit;
}

// True if cp (physical) lies in the git directory g, as gitinfo names it; hit gets the physical spelling of g then.
// A g that is not there yet counts as well: a tool must not be the one to write its config.
fn in_git(cp: const u8[:], g: const u8[:], hit: u8[>..]&) -> bool {
    var gp: u8[>..] = [];
    if ::is_dir(g) { gp.append(g); }   // there: gitinfo has resolved it
    else { var gn: u8[>..] = []; norm(g, gn); physical(gn, 0, gp); }
    guard under_any_case(cp, gp) else { return false; }
    hit.append(gp);
    return true;
}

// True if d is a git directory by what is in it, as git itself tells one: a HEAD that is one, with objects and refs
// beside it, or with a commondir file that says where those are (the git directory of a linked worktree). A folder
// that is merely named hooks, or has a file named HEAD or config, is not one.
fn is_gitdir(d: const u8[:]) -> bool {
    var head: u8[>..] = [];
    guard gitinfo::read_trim(str(d, "/HEAD"), head) else { return false; }
    guard starts_with(head, "ref:") || gitinfo::is_commit(head) else { return false; }
    return (::is_dir(str(d, "/objects")) && ::is_dir(str(d, "/refs"))) || ::file_exists(str(d, "/commondir"));
}

// The repository git finds from cw (physical), found the way git finds it and without a process: the nearest folder
// upward that has a .git entry, or that is a git directory itself (a bare repository, or cw lies in a .git).
// gd, cm: its git directory and common directory. False: there is none, or its .git entry cannot be read (git
// refuses it too).
fn find_repo(cw: const u8[:], gd: u8[>..]&, cm: u8[>..]&) -> bool {
    var d: u8[>..] = []; d.append(cw);
    loop {
        var dot: u8[>..] = [];
        let entry = gitinfo::dot_git(d, dot);
        if entry || is_gitdir(d) { return gitinfo::resolve_dirs(if entry { dot[..] } else { d[..] }, gd, cm); }
        if d.len <= 1 { return false; }
        gitinfo::parent(d);
    }
}

// Results of sys::at_read, at_write and at_unlink.
let AT_OK:      i32 = 1;
let AT_ABSENT:  i32 = 0;   // no such file
let AT_LINK:    i32 = -1;  // a symbolic link is on the way now: the tree changed after the check
let AT_PROGRAM: i32 = -5;  // sys::at_write_guarded: the file there is executable, and this write may not replace one
// What sys::at_open and fd_open return besides a descriptor and AT_LINK.
let AT_SHUT:     i32 = -2;   // a file is there that cannot be opened
let AT_NONE:     i32 = -3;   // nothing is there
let AT_SHUT_DIR: i32 = -4;   // a folder is there that cannot be opened

// The refusal for AT_LINK.
fn link_met(path: const u8[:], err: u8[>..]&) {
    err.append(str("refused: '", path, "' now goes through a symbolic link that was not there when the path was checked; it was left as it is"));
}

// Checks that tool writes to `path` (absolute, normalized) are allowed. On refusal appends reason to err.
fn check_write(cfg: const jc::Config&, path: const u8[:], err: u8[>..]&) -> bool {
    var root: u8[>..] = []; var rel: u8[>..] = [];
    return check_write_at(cfg, path, root, rel, err);
}

// check_write that also hands out what it checked: the physical working directory `root` and the physical path
// `rel` of the target below it. The target is then read and written with sys::at_*(root, rel), never by `path`
// again: a second look at `path` may resolve to somewhere else than the check saw.
fn check_write_at(cfg: const jc::Config&, path: const u8[:], root: u8[>..]&, rel: u8[>..]&, err: u8[>..]&) -> bool {
    var cp: u8[>..] = [];
    if !canon(path, cp) { err.append(str("refused: cannot resolve '", path, "' (dangling or broken symlink?)")); return false; }
    var cw0: u8[>..] = []; norm(cfg.cwd, cw0);
    var cw:  u8[>..] = [];
    if !canon(cw0, cw) { err.append(str("refused: cannot resolve the working directory '", cw0, "'")); return false; }
    if !under(cp, cw) || cp == cw {
        err.append(str("refused: '", path, "' resolves outside the working directory (", cw, "); file tools may only write inside it"));
        return false;
    }
    // .git/config and .git/hooks name programs that git runs, so an edit there is a command without bash approval.
    // Only the part below the working directory counts.
    if in_git_dir(cp[cw.len..]) || (under(path, cw0) && in_git_dir(path[cw0.len..])) {
        err.append(str("refused: '", path, "' is inside a .git directory; use git commands instead"));
        return false;
    }
    // The name is not all. A folder on the way to the target that is a git directory by its content is one under
    // any name and whichever repository it belongs to: one around the working directory can keep its own in here.
    var up: u8[>..] = []; up.append(cp); gitinfo::parent(up);
    while up.len > cw.len {
        if is_gitdir(up) { err.append(str("refused: '", path, "' is inside a git directory (", up, "); use git commands instead")); return false; }
        gitinfo::parent(up);
    }
    // And for the repository the working directory is in, the folders git uses are looked up: .git can be a link to a
    // folder of the project, or a file that names one that is not there yet, a linked worktree has a second folder
    // with the config and the hooks (the common directory), and the working directory can be a bare repository.
    // No process: the .git entry is read.
    var gd: u8[>..] = []; var cm: u8[>..] = [];
    if find_repo(cw, gd, cm) {
        var hit: u8[>..] = [];
        if !in_git(cp, gd, hit) && cm != gd { in_git(cp, cm, hit); }
        if hit.len > 0 {
            err.append(str("refused: '", path, "' is inside the git directory of this repository (", hit, "); use git commands instead"));
            return false;
        }
    }
    var h:              u8[>..] = []; ::env("HOME", h);
    var protected_dirs: u8[>..] = [];
    if h.len > 0 { protected_dirs.append(str(h, "/.jgoose\n")); }
    if cfg.home.len > 0 { protected_dirs.append(str(cfg.home, "\n")); }
    var bad = false;
    each_split(protected_dirs, '\n') { d =>
        if d.len > 0 && !bad {
            var dn: u8[>..] = []; norm(d, dn);
            var dc: u8[>..] = [];
            // Unresolvable protected dir: compare lexically only (an empty dc would match every path).
            if canon(dn, dc) { if under(cp, dc) { bad = true; } }
            if under(path, dn) { bad = true; }
        }
    };
    if bad || project_config(cp, cw) || ends_with(cp, "/.jgoose/hooks.json") || ends_with(path, "/.jgoose/hooks.json") {
        err.append(str("refused: '", path, "' is jgoose configuration (hooks/MCP servers/trust/config) and cannot be written by tools"));
        return false;
    }
    root.append(cw);
    rel.append(cp[if cw == "/" { 1 } else { cw.len + 1 }..]);
    return true;
}
