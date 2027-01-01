// Path resolution and write confinement for file tools. OWNER: tools lane.
namespace tpath;
import std;
import os;
import src.types;
import src.sys;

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

// True if a component of p is ".git" in any letter case (macOS file systems ignore case).
fn in_git_dir(p: const u8[:]) -> bool {
    var hit = false;
    each_split(p, '/') { s =>
        if s.len == 4 && s[0] == '.' && (s[1] | 32) == 'g' && (s[2] | 32) == 'i' && (s[3] | 32) == 't' { hit = true; }
    };
    return hit;
}

// Results of sys::at_read, at_write and at_unlink.
let AT_OK:     i32 = 1;
let AT_ABSENT: i32 = 0;    // no such file
let AT_LINK:   i32 = -1;   // a symbolic link is on the way now: the tree changed after the check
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
    if bad || ends_with(cp, "/.jgoose/hooks.json") || ends_with(path, "/.jgoose/hooks.json") {
        err.append(str("refused: '", path, "' is jgoose configuration (hooks/trust/config) and cannot be written by tools"));
        return false;
    }
    root.append(cw);
    rel.append(cp[if cw == "/" { 1 } else { cw.len + 1 }..]);
    return true;
}
