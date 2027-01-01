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
// base: that folder, where git runs hooks (the top of the work tree, or the bare repository). gd, cm: its git
// directory and common directory. False: there is none, or its .git entry cannot be read (git refuses it too).
fn find_repo(cw: const u8[:], base: u8[>..]&, gd: u8[>..]&, cm: u8[>..]&) -> bool {
    var d: u8[>..] = []; d.append(cw);
    loop {
        var dot: u8[>..] = [];
        let entry = gitinfo::dot_git(d, dot);
        if entry || is_gitdir(d) {
            base.append(d);
            return gitinfo::resolve_dirs(if entry { dot[..] } else { d[..] }, gd, cm);
        }
        if d.len <= 1 { return false; }
        gitinfo::parent(d);
    }
}

// ---- the folder git takes hooks from ----
// core.hooksPath moves the hooks out of the git directory, often into the work tree (husky and other hook managers
// set it so), and a hook is a program that the user's next git command runs. Where it points is git's to say: the
// repository's config, the files that includes, the config of one work tree, the user's own and the system's all
// count, with git's precedence. So git is asked, once, and the answer is kept for as long as the config files that
// git read are byte for byte the same. They are looked at on every write, which costs a few file reads and no
// process, and sees a change whoever made it: a command jgoose ran, or the user in another terminal.
var hp_repo:  u8[>..] = [];   // the repository the answer is for: where git runs, git directory, common directory
var hp_files: u8[>..] = [];   // the config files git read for it besides the usual ones, one per line
var hp_state: u8[>..] = [];   // the names and content of all of them, read before git was asked
var hp_value: u8[>..] = [];   // core.hooksPath as git resolves it; empty: not set. One per line where git could not say

fn add_file(files: u8[>..]&, f: const u8[:]) {
    guard f.len > 0 && find(f, "\n") < 0 else { return; }
    var hit = false;
    each_split(files, '\n') { if it == f { hit = true; } };
    if !hit { files.append(f); files.push('\n'); }
}
// The config files git always looks at for a repository with git directory gd and common directory cm. And HEAD:
// a config can include a file for one branch only (includeIf onbranch), so the answer can change with the branch.
fn usual_config(gd: const u8[:], cm: const u8[:], files: u8[>..]&) {
    add_file(files, str(cm, "/config"));
    add_file(files, str(gd, "/config.worktree"));
    add_file(files, str(gd, "/HEAD"));
    var g: u8[>..] = []; var h: u8[>..] = []; var x: u8[>..] = []; var s: u8[>..] = [];
    ::env("HOME", h);
    if ::env("GIT_CONFIG_GLOBAL", g) && g.len > 0 { add_file(files, g); }
    else {
        if ::env("XDG_CONFIG_HOME", x) && x.len > 0 { add_file(files, str(x, "/git/config")); }
        else if h.len > 0 { add_file(files, str(h, "/.config/git/config")); }
        if h.len > 0 { add_file(files, str(h, "/.gitconfig")); }
    }
    // Where the system's config usually is. Not knowing it is no harm: git names the file, and it is asked once more.
    if ::env("GIT_CONFIG_SYSTEM", s) && s.len > 0 { add_file(files, s); }
    else { add_file(files, "/etc/gitconfig"); add_file(files, "/opt/homebrew/etc/gitconfig"); add_file(files, "/usr/local/etc/gitconfig"); }
}
fn config_state(files: const u8[:], out: u8[>..]&) {
    each_split(files, '\n') { f =>
        guard f.len > 0;
        var text: u8[>..] = [];
        out.append(f); out.push(0); out.push(if ::read_file(f, text) { 1 } else { 2 }); out.append(text); out.push(0);
    };
}

// For when git could not be asked (there is none to run, the sandbox blocks every command, it cannot parse a file):
// every value that any of the config files gives hooksPath, one per line. More than git would use, never less.
fn named_hooks_paths(state: const u8[:], out: u8[>..]&) {
    var h: u8[>..] = []; ::env("HOME", h);
    each_split(state, '\n') { line =>
        let left, right, has = split_once(line, '=');
        let key = trim(left[rfind(left, "]") + 1..]);   // "[core] hooksPath = x" is one line to git as well
        guard has && key.len == 9 && under_any_case(key, "hookspath");
        var v = trim(right);
        if v.len > 1 && v[0] == '"' && v[v.len - 1] == '"' { v = v[1..v.len - 1]; }
        guard v.len > 0;
        if v == "~" || starts_with(v, "~/") { out.append(h); out.append(v[1..]); } else { out.append(v); }
        out.push('\n');
    };
}

// core.hooksPath for the repository git finds from cw: a path as git expands it, relative ones as they are written
// (they count from base). Empty: not set.
fn hooks_path(cw: const u8[:], base: const u8[:], gd: const u8[:], cm: const u8[:], out: u8[>..]&) {
    let repo = str(base, "\n", gd, "\n", cm);
    if repo != hp_repo { hp_files.clear(); hp_state.clear(); hp_value.clear(); }
    // Two rounds at most when something changed: a file that git names for the first time (an included one, the
    // system's) is read before git is asked once more, so that what is kept is never older than the answer.
    for round in 0..3 {
        var files: u8[>..] = []; usual_config(gd, cm, files);
        each_split(hp_files, '\n') { add_file(files, it); };
        var state: u8[>..] = []; config_state(files, state);
        if repo == hp_repo && state == hp_state { break; }
        // Reading the config runs nothing, so this is plain git: the options of gitinfo::cmd() would answer in place
        // of the config (they set core.hooksPath themselves). The list is everything git reads, in the order it
        // counts: "<where from>\0<key>\n<value>\0". It names the files, and the last core.hookspath in it is in force.
        var o: u8[>..] = [];
        let code = sys::run(str(sys::GIT, " config --list --show-origin -z 2>/dev/null"), cw, 10000, o);
        var n = 0; var val: u8[>..] = [];
        each_split(o, 0) { piece =>
            n++;
            if n % 2 == 1 && starts_with(piece, "file:") && piece.len > 5 {
                var f: u8[>..] = [];
                if piece[5] == '/' { norm(piece[5..], f); } else { norm(str(base, "/", piece[5..]), f); }
                add_file(hp_files, f);
            }
            if n % 2 == 0 && starts_with(piece, "core.hookspath\n") { val.clear(); val.append(piece[15..]); }
        };
        // "~user/..." and the like: git expands them, and only git knows how
        if val.len > 0 && (val[0] == ':' || (val[0] == '~' && val != "~" && !starts_with(val, "~/"))) {
            val.clear();
            if sys::run(str(sys::GIT, " config --type=path --get core.hooksPath 2>/dev/null"), cw, 10000, val) != 0 { val.clear(); }
        } else if val.len > 0 && val[0] == '~' { var h: u8[>..] = []; ::env("HOME", h); h.append(val[1..]); val.clear(); val.append(h); }
        hp_repo.clear(); hp_repo.append(repo);
        hp_state.clear(); hp_state.append(state);
        hp_value.clear();
        if code == 0 { hp_value.append(trim_end(val)); } else { named_hooks_paths(state, hp_value); }
    }
    out.append(hp_value);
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
    var top: u8[>..] = []; var gd: u8[>..] = []; var cm: u8[>..] = [];
    if find_repo(cw, top, gd, cm) {
        var hit: u8[>..] = [];
        if !in_git(cp, gd, hit) && cm != gd { in_git(cp, cm, hit); }
        if hit.len > 0 {
            err.append(str("refused: '", path, "' is inside the git directory of this repository (", hit, "); use git commands instead"));
            return false;
        }
        var hv:    u8[>..] = []; hooks_path(cw, top, gd, cm, hv);
        var hooks: u8[>..] = [];
        each_split(hv, '\n') { v =>
            guard v.len > 0 && hooks.len == 0;
            var hn: u8[>..] = [];
            if v[0] == '/' { norm(v, hn); } else { norm(str(top, "/", v), hn); }
            var hd: u8[>..] = []; physical(hn, 0, hd);
            if under_any_case(cp, hd) { hooks.append(hd); }
        };
        if hooks.len > 0 {
            err.append(str("refused: '", path, "' is inside the folder git takes hooks from in this repository (", hooks, ", set by core.hooksPath). A file there runs as a program on your next git command, so tools do not write it: change it yourself"));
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
