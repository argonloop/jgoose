// Sandbox policy for shell commands (O5). OWNER: sandbox lane.
// Mode: OFF 0, ON 1 (writes only under cwd and temp dirs, never the jgoose home, no network), NET 2 (same, network allowed).
// apply() installs a jc_run prefix in the shim (sandbox-exec on macOS, bwrap or `unshare -rn` on Linux) and
// exports JGOOSE_SANDBOX so subagent children inherit the mode. jc_proc_open (MCP, hooks, subagents) is not wrapped.
namespace sandbox;
import std;
import os;
import src.types;
import src.sys;

let OFF: i32 = 0;
let ON:  i32 = 1;
let NET: i32 = 2;

var mode:         i32     = 0;
var backend_name: u8[>..] = [];   // "" = not probed yet
var backend_path: u8[>..] = [];   // exact system path used in the successful probe
var blocked = false;    // requested mode cannot be started safely
var enforced = false;   // a backend that restricts both writes and network is installed
var strict = false;     // set by the injection guard: also protect .git, and cut local sockets and other apps
var git_safe = false;   // the strict profile that was built keeps commands out of every place git takes programs from (see git_places)
var git_ro: u8[>..] = [];   // what it makes read-only for that besides .git, one path a line
var script: u8[>..] = [];   // real path of the file the next command runs, set by bench::run_check: readable in bwrap's empty /tmp
var warned = false;
var chosen = false;   // the user picked the mode (flag, env or /sandbox); false = it is only the default

// "on" | "off" | "net" (plus 1/0/true/false/yes/no) -> mode, -1 if unknown.
fn parse_mode(s: const u8[:]) -> i32 {
    let t = trim(s);
    if t == "on" || t == "1" || t == "true" || t == "yes" { return ON; }
    if t == "off" || t == "0" || t == "false" || t == "no" { return OFF; }
    if t == "net" { return NET; }
    return -1;
}

fn mode_name(m: i32) -> const u8[:] {
    if m == ON { return "on"; }
    if m == NET { return "net"; }
    return "off";
}

// Precedence: CLI flag (-1 = none) > JGOOSE_SANDBOX env (-1 = unset/invalid) > ON with --yes, else OFF.
fn default_mode(flag: i32, env_mode: i32, auto_approve: bool) -> i32 {
    if flag >= 0 { return flag; }
    if env_mode >= 0 { return env_mode; }
    if auto_approve { return ON; }
    return OFF;
}

fn sbpl_str(out: u8[>..]&, s: const u8[:]) {
    out.push('"');
    for c in s { if c == '"' || c == '\\' { out.push('\\'); } out.push(c); }
    out.push('"');
}

// SBPL profile for sandbox-exec: reads allowed, writes only under `dirs` (newline-separated) and /dev,
// IP network denied unless allow_net (unix sockets stay allowed).
fn profile(dirs: const u8[:], allow_net: bool, out: u8[>..]&) {
    out.append("(version 1)\n(allow default)\n(deny file-write*)\n(allow file-write*\n  (subpath \"/dev\")");
    each_split(dirs, '\n') { d =>
        if d.len > 0 { out.append("\n  (subpath "); sbpl_str(out, d); out.append(")"); }
    };
    out.append(")\n");
    if !allow_net { out.append("(deny network-outbound (remote ip))\n(deny network-inbound (local ip))\n(deny network-bind (local ip))\n"); }
}

fn arg(out: u8[>..]&, a: const u8[:]) { out.append(a); out.push(0); }

// NUL-separated argv prefix for bwrap.
fn bwrap_spec(exe: const u8[:], dirs: const u8[:], allow_net: bool, out: u8[>..]&) {
    arg(out, exe); arg(out, "--ro-bind"); arg(out, "/"); arg(out, "/");
    arg(out, "--dev"); arg(out, "/dev"); arg(out, "--proc"); arg(out, "/proc");
    each_split(dirs, '\n') { d =>
        if d.len > 0 { arg(out, "--bind"); arg(out, d); arg(out, d); }
    };
    if !allow_net { arg(out, "--unshare-net"); }
    arg(out, "--die-with-parent");
}

// jgoose's own configuration. Hooks, MCP servers and the trust store there decide what runs outside the sandbox,
// so a sandboxed command that could write it would escape. Denied also when the project dir contains it.
fn protected_dirs(cfg: const jc::Config&, out: u8[>..]&) {
    add_dir(out, cfg.home);
    var h: u8[>..] = [];
    if ::env("HOME", h) && h.len > 0 { add_dir(out, str(h, "/.jgoose")); }
}
// Both go after the writable dirs: the last matching SBPL rule, and the last bwrap mount, wins.
fn profile_protect(dirs: const u8[:], out: u8[>..]&) {
    each_split(dirs, '\n') { d =>
        if d.len > 0 { out.append("(deny file-write* (subpath "); sbpl_str(out, d); out.append("))\n"); }
    };
}
fn bwrap_protect(dirs: const u8[:], out: u8[>..]&) {
    each_split(dirs, '\n') { d =>
        if d.len > 0 { arg(out, "--ro-bind-try"); arg(out, d); arg(out, d); }
    };
}

// strict: git runs hooks and config entries outside the sandbox later, and has many files that point to others
// (commondir, gitdir, modules). So everything in any .git is read-only, and no new repository can be made, bare ones
// (a HEAD file) included. The project folder itself may not be renamed, or a command could swap it.
// The places git takes programs from that are not in a .git are added by profile_git.
fn profile_strict(cfg: const jc::Config&, net: bool, out: u8[>..]&) {
    out.append("(deny file-write* (regex #\"/\\.[gG][iI][tT](/|$)\") (regex #\"/[hH][eE][aA][dD]$\"))\n");
    var c: u8[>..] = []; add_dir(c, cfg.cwd);
    out.append("(deny file-write* (literal "); sbpl_str(out, trim(c)); out.append("))\n");
    if !net { out.append("(deny network*)\n"); }   // local sockets too: DNS, Docker, agents
    out.append("(deny lsopen)\n(deny appleevent-send)\n(deny job-creation)\n");
}
fn below(p: const u8[:], dir: const u8[:]) -> bool { return p == dir || (p.len > dir.len && starts_with(p, dir) && p[dir.len] == '/'); }

// bwrap can only protect paths that exist: the project's own .git here, the rest in bwrap_git. /run and /tmp hold
// sockets of services outside the sandbox (Docker, ssh-agent, X11), so a command gets empty ones; the project and an
// own temp dir are put back.
fn bwrap_strict(cfg: const jc::Config&, dirs: const u8[:], prot: const u8[:], out: u8[>..]&) {
    var c: u8[>..] = []; add_dir(c, cfg.cwd);
    let cwd = trim(c);
    arg(out, "--tmpfs"); arg(out, "/run");
    if cwd != "/tmp" {
        arg(out, "--tmpfs"); arg(out, "/tmp");
        each_split(dirs, '\n') { if it != "/tmp" && it != cwd && below(it, "/tmp") { arg(out, "--dir"); arg(out, it); } };
        if below(cwd, "/tmp") { arg(out, "--bind"); arg(out, cwd); arg(out, cwd); }
        if below(script, "/tmp") && !below(script, cwd) { arg(out, "--ro-bind-try"); arg(out, script); arg(out, script); }
        bwrap_protect(prot, out);
    }
    bwrap_protect(str(cwd, "/.git\n"), out);
}
// A listening socket of some service that a strict bwrap command could still reach: paths are not cut off by the missing
// network. Looked up before each command, because services come and go.
fn host_socket(cfg: const jc::Config&) -> bool {
    var t: u8[>..] = [];
    guard ::read_file("/proc/net/unix", t) else { return true; }
    var c: u8[>..] = []; add_dir(c, cfg.cwd);
    let cwd = trim(c);
    var hit = false;
    each_split(t, '\n') {
        let k = find(it, " /");
        if !hit && k >= 0 {
            let p = it[k + 1..];
            let hidden = (below(p, "/tmp") && cwd != "/tmp" && !below(p, cwd)) || below(p, "/run") || below(p, "/var/run");
            if !hidden && sys::can_write(p) == 1 { hit = true; }
        }
    };
    return hit;
}

// ---- what git runs later ----
// Git runs programs by itself: the hooks in its hooks folder, and what its config files name (core.fsmonitor on every
// status, a pager, an alias, a filter). A command that could write one of those places would leave something for the
// user's next plain `git status`, which runs outside the sandbox. So the strict profile makes them read-only, and
// git_safe says whether it could: only then does the injection guard let commands run without a question.
// The places, for the repository git finds from the working directory: its git dir and common dir (config, hooks, info;
// a linked worktree has the two apart), the folder core.hooksPath names in any config file, and every config file git
// reads, with the files those include. Git is asked, which reads config and runs nothing (see gitinfo.goose).
// Not followed: what the hooks and the config commands go on to run (a husky hook that calls `npm test`, a filter
// `sh ./clean.sh`). Those are project files like any other, and the project stays writable.
// The list is made when the profile is built, from the config files, which no contained command can write after that.

fn has_line(list: const u8[:], p: const u8[:]) -> bool {
    var hit = false;
    each_split(list, '\n') { if it == p { hit = true; } };
    return hit;
}
// p is in one of dirs.
fn within(p: const u8[:], dirs: const u8[:]) -> bool {
    var hit = false;
    each_split(dirs, '\n') { if it.len > 0 && below(p, it) { hit = true; } };
    return hit;
}
// That, or one of them is in p: who can write the dir can write p, or a part of it.
fn touches(p: const u8[:], dirs: const u8[:]) -> bool {
    var hit = within(p, dirs);
    each_split(dirs, '\n') { if it.len > 0 && below(it, p) { hit = true; } };
    return hit;
}
fn there(p: const u8[:]) -> bool { return ::file_exists(p) || ::is_dir(p); }

// The absolute path p with its links resolved, as one more line of out. What is not there yet keeps its name below the
// deepest folder that is. False when a command could change where p leads: a link on the way lies in one of dirs, so
// it could be replaced (a name spelled another way than on disk looks the same from here and counts as one), or the
// part that is missing starts at a link to nowhere or has ".." in it.
fn place(p: const u8[:], dirs: const u8[:], out: u8[>..]&) -> bool {
    guard p.len > 0 && p[0] == '/' else { return false; }
    var r: u8[>..] = []; var ok = true; var missing = false;
    each_split(p, '/') {
        guard ok && it.len > 0 && it != ".";
        if it == ".." { ok = !missing; r.resize(max(rfind(r, "/"), 0)); } else { r.push('/'); r.append(it); }
        guard ok && !missing && it != "..";
        var t: u8[>..] = [];
        if sys::realpath_raw(r, t) != 0 {
            if t != r {
                ok = !within(r, dirs);
                r.clear(); if t != "/" { r.append(t); }
            }
        } else {
            missing = true;
            let fd = sys::at_open(r);   // -3: nothing is there
            if fd >= 0 { sys::fd_close(fd); }
            ok = fd == -3;
        }
    };
    guard ok else { return false; }
    if r.len == 0 { r.push('/'); }
    if !has_line(out, r) { out.append(r); out.push('\n'); }
    return true;
}
// A path in a config value the way git reads it: ~/ is the home folder, and what is not absolute starts at base.
// False for what cannot be placed: ~user/, %(prefix)/, no base.
fn config_path(val: const u8[:], base: const u8[:], out: u8[>..]&) -> bool {
    if starts_with(val, "~/") {
        var h: u8[>..] = [];
        guard ::env("HOME", h) && h.len > 0 && h[0] == '/' else { return false; }
        out.append(h); out.append(val[1..]);
        return true;
    }
    guard val.len > 0 && val[0] != '~' && !starts_with(val, "%(prefix)/") else { return false; }
    if val[0] != '/' {
        guard base.len > 0 else { return false; }
        out.append(base); out.push('/');
    }
    out.append(val);
    return true;
}

// One more line of out: p, from cwd when it is not absolute. False for a path that does not fit on a line.
fn named(cwd: const u8[:], p: const u8[:], out: u8[>..]&) -> bool {
    guard p.len > 0 && find(p, "\n") < 0 else { return false; }
    if p[0] != '/' { out.append(cwd); out.push('/'); }
    out.append(p); out.push('\n');
    return true;
}
// The places as git names them, one a line, links not resolved yet (place does that). top: the top of the work tree,
// empty when there is none. False when they cannot be listed for sure; then nothing counts as protected.
fn git_places(cfg: const jc::Config&, out: u8[>..]&, top: u8[>..]&) -> bool {
    var c: u8[>..] = []; add_dir(c, cfg.cwd);
    let cwd = trim(c);
    var o: u8[>..] = [];
    let rc = sys::run(str("LC_ALL=C ", sys::GIT, " rev-parse --absolute-git-dir --git-common-dir --is-bare-repository --show-toplevel 2>&1"), cwd, 10000, o);
    // Git dir, common dir, "true" for a bare repository, the top. In place of a line, and anywhere among them, git's
    // word on what is missing: no repository at all, or no top (a bare one, or the working directory is in a git dir).
    var l: const u8[:][>..] = []; var fatal: u8[>..] = [];
    each_split(trim_end(o), '\n') { if starts_with(it, "fatal: ") { fatal.append(it); } else { l.push(it); } };
    let found = !starts_with(fatal, "fatal: not a git repository");
    var base: u8[>..] = [];   // where git runs hooks, which is where a core.hooksPath that is not absolute starts
    if found {
        let no_top = l.len == 3 && starts_with(fatal, "fatal: this operation must be run in a work tree");
        guard (no_top || (rc == 0 && l.len == 4 && fatal.len == 0)) && (l[2] == "true" || l[2] == "false") else { return false; }
        guard named(cwd, l[0], out) && named(cwd, l[1], out) else { return false; }
        if !no_top {
            guard sys::realpath(l[3], top) else { return false; }
            base.append(top);
        } else if l[2] == "true" { base.append(l[0]); }
    }
    var cf: u8[>..] = [];
    guard sys::run(str(sys::GIT, " config --list --show-origin --includes -z 2>/dev/null"), cwd, 10000, cf) == 0 else { return false; }
    // Each entry is "file:<path>" NUL "<key>" LF "<value>" NUL, the path as git was given it.
    var ok = true; var n = 0; var file: u8[>..] = []; var hooks: u8[>..] = [];
    each_split(cf, 0) {
        n++;
        if n % 2 == 1 {
            file.clear();
            if starts_with(it, "file:") { ok = named(cwd, it[5..], file) && ok; out.append(file); }
        } else {
            let key, val, _f = split_once(it, '\n');
            if key == "core.hookspath" { hooks.clear(); hooks.append(val); }   // the last one counts
            else if key == "include.path" || (starts_with(key, "includeif.") && ends_with(key, ".path")) {
                // A file that is included but missing or empty has no entry of its own, and a command could make it.
                // And which files count must not depend on the branch: the user changes that later.
                var inc: u8[>..] = [];
                ok = !starts_with(key, "includeif.onbranch:") && config_path(val, file[..max(rfind(file, "/"), 0)], inc) && named(cwd, inc, out) && ok;
            }
        }
    };
    if found && hooks.len > 0 {
        var hp: u8[>..] = [];
        ok = config_path(hooks, base, hp) && named(cwd, hp, out) && ok;
    }
    // The user's own config files count while they are missing or empty as well.
    var g: u8[>..] = []; var h: u8[>..] = []; var x: u8[>..] = [];
    if ::env("GIT_CONFIG_GLOBAL", g) && g.len > 0 { ok = named(cwd, g, out) && ok; }
    else if ::env("HOME", h) && h.len > 0 {
        if !::env("XDG_CONFIG_HOME", x) || x.len == 0 { x.clear(); x.append(h); x.append("/.config"); }
        ok = named(cwd, str(h, "/.gitconfig"), out) && named(cwd, str(x, "/git/config"), out) && ok;
    }
    return ok;
}

// A part of p is ".git" in any letter case: the rule of profile_strict has it already.
fn in_dot_git(p: const u8[:]) -> bool {
    var hit = false;
    each_split(p, '/') {
        if it.len == 4 && it[0] == '.' && (it[1] == 'g' || it[1] == 'G') && (it[2] == 'i' || it[2] == 'I') && (it[3] == 't' || it[3] == 'T') { hit = true; }
    };
    return hit;
}
// sandbox-exec can forbid a path whether it exists or not, and it compares names the way the file system does (letter
// case, accents). For each place a command could write, the place and all below it are denied, and so is every folder
// from it up to the writable one: a command could otherwise move one aside and put its own in that spot. Such a rule
// for one folder keeps it from being renamed or replaced; what is in it stays writable.
// False when a place is not known for sure. The ones that are known are protected all the same: a command that a
// person then approves still runs in this profile.
fn profile_git(cfg: const jc::Config&, dirs: const u8[:], out: u8[>..]&) -> bool {
    var names: u8[>..] = []; var top: u8[>..] = [];
    var ok = git_places(cfg, names, top);
    var places: u8[>..] = [];
    each_split(names, '\n') { if it.len > 0 { ok = place(it, dirs, places) && ok; } };
    each_split(places, '\n') { p =>
        guard p.len > 0 && !in_dot_git(p) && touches(p, dirs);
        out.append("(deny file-write* (subpath "); sbpl_str(out, p); out.append("))\n");
        git_ro.append(p); git_ro.push('\n');
        var k = rfind(p, "/");
        while k > 0 && within(p[..k], dirs) {
            var rule: u8[>..] = [];
            rule.append("(deny file-write* (literal "); sbpl_str(rule, p[..k]); rule.append("))\n");
            if find(out, rule) < 0 { out.append(rule); }
            k = rfind(p[..k], "/");
        }
    };
    return ok;
}

// bwrap protects a path by mounting it read-only, which takes a path that exists. And a folder above a mount can be
// moved aside with it, unless that folder is a mount itself, as the writable dirs are. So commands are contained only
// when the project has a .git of its own that is no link (bwrap_strict mounts it read-only, a file as well, and then
// no other can be put there), git finds its repository there, and each place a command could write exists right in
// a writable dir. Submodules are not covered: each has a .git file of its own that a command could replace.
// A linked worktree, as /try makes them, is covered when its git dir and the common dir are out of reach, as they are
// in the main repository next to it: the .git file that points there is mounted read-only.
fn bwrap_git(cfg: const jc::Config&, dirs: const u8[:], out: u8[>..]&) -> bool {
    var c: u8[>..] = []; add_dir(c, cfg.cwd);
    let cwd = trim(c);
    let dot = str(cwd, "/.git");
    var rd: u8[>..] = [];
    guard sys::realpath(dot, rd) && rd == dot && !::file_exists(str(cwd, "/.gitmodules")) else { return false; }
    var names: u8[>..] = []; var top: u8[>..] = [];
    var ok = git_places(cfg, names, top) && top == cwd;
    // What a command can write on the host: its /run and /tmp are empty ones of its own (bwrap_strict).
    var open: u8[>..] = [];
    each_split(dirs, '\n') {
        if it.len > 0 && (it == cwd || (!below(it, "/run") && (cwd == "/tmp" || !below(it, "/tmp")))) { open.append(it); open.push('\n'); }
    };
    var places: u8[>..] = [];
    each_split(names, '\n') { if it.len > 0 { ok = place(it, open, places) && ok; } };
    each_split(places, '\n') { p =>
        guard p.len > 0 && !below(p, dot) && touches(p, open);
        let k = rfind(p, "/");
        if k > 0 && has_line(open, p[..k]) && there(p) {
            arg(out, "--ro-bind"); arg(out, p); arg(out, p);
            git_ro.append(p); git_ro.push('\n');
        } else { ok = false; }
    };
    return ok;
}

fn add_dir(out: u8[>..]&, p: const u8[:]) {
    guard p.len > 0 else { return; }
    var r: u8[>..] = [];
    if sys::realpath_raw(p, r) == 0 || r.len == 0 { r.clear(); r.append(p); }
    while r.len > 1 && r[r.len - 1] == '/' { r.pop(); }
    out.append(r); out.push('\n');
}

// Writable dirs: cwd, temp dirs.
fn writable_dirs(cfg: const jc::Config&, out: u8[>..]&) {
    add_dir(out, cfg.cwd);
    add_dir(out, "/tmp");
    var t: u8[>..] = [];
    if ::env("TMPDIR", t) && t.len > 0 { add_dir(out, t); }
    if sys::is_macos() != 0 { add_dir(out, "/private/var/folders"); }
}

// Probe through the same native path validation and exec used for real commands.
fn try_backend(name: const u8[:], exe: const u8[:]) -> bool {
    var spec: u8[>..] = [];
    if name == "bwrap" { bwrap_spec(exe, "", false, spec); }
    else {
        arg(spec, exe);
        if name == "sandbox-exec" { arg(spec, "-p"); arg(spec, "(version 1)(allow default)"); }
        else { arg(spec, "-rn"); }
    }
    sys::sandbox_set(spec, "");
    var o: u8[>..] = [];
    let rc = sys::run(":", "", 5000, o);
    sys::sandbox_set("", "");
    if rc != 0 { return false; }
    backend_name.append(name);
    backend_path.append(exe);
    return true;
}

// Cache only in this process. Each new process probes its own system executables.
fn backend() -> const u8[:] {
    if backend_name.len == 0 {
        if sys::is_macos() != 0 {
            try_backend("sandbox-exec", "/usr/bin/sandbox-exec");
        } else if !try_backend("bwrap", "/usr/bin/bwrap") && !try_backend("bwrap", "/bin/bwrap")
            && !try_backend("unshare", "/usr/bin/unshare") {
            try_backend("unshare", "/bin/unshare");
        }
        if backend_name.len == 0 { backend_name.append("none"); }
    }
    return backend_name;
}

fn backend_outside(dirs: const u8[:]) -> bool {
    var safe = true;
    each_split(dirs, '\n') { d =>
        if d == "/" || (d.len > 0 && below(backend_path, d)) { safe = false; }
    };
    return safe;
}

fn hint(cfg: const jc::Config&, m: i32, out: u8[>..]&) {
    out.append("\n[sandbox] this may have been blocked by the jgoose sandbox (mode ");
    out.append(mode_name(m));
    out.append(": writes only under the project dir and temp dirs, never ");
    out.append(cfg.home);
    if strict { out.append(", nor .git after untrusted content was read"); }
    if strict && git_ro.len > 0 {
        out.append(", nor where git takes hooks and settings from (");
        var n = 0;
        each_split(git_ro, '\n') { if it.len > 0 { if n > 0 { out.append(", "); } out.append(it); n++; } };
        out.push(')');
    }
    if strict && backend() == "bwrap" { out.append(", with an empty /tmp for each command"); }
    if m == ON { out.append(", no network"); }
    out.append("). To allow it: /sandbox net (network) or /sandbox off, or restart with --no-sandbox or JGOOSE_SANDBOX=off.");
}

// Activates mode m for jc_run and exports it. Returns false (with a warning in warn) when no backend can enforce it.
fn apply(cfg: const jc::Config&, m: i32, warn: u8[>..]&) -> bool {
    mode = m; blocked = false; enforced = false; git_safe = false; git_ro.clear();
    sys::setenv("JGOOSE_SANDBOX", mode_name(m));
    sys::sandbox_set("", "");
    guard m != OFF else { return true; }
    let b = backend();
    var dirs: u8[>..] = []; writable_dirs(cfg, dirs);
    var prot: u8[>..] = []; protected_dirs(cfg, prot);
    var spec: u8[>..] = [];
    if !backend_outside(dirs) || b == "none" || (b == "unshare" && m == NET) {
        warn.append("sandbox: no trusted backend available for this mode and writable directories; shell commands are blocked (use /sandbox off to disable)");
        blocked = true;
        sys::sandbox_set("", warn);
        return false;
    }
    if b == "sandbox-exec" {
        var p: u8[>..] = []; profile(dirs, m == NET, p);
        profile_protect(prot, p);
        if strict { profile_strict(cfg, m == NET, p); git_safe = profile_git(cfg, dirs, p); }
        enforced = true;
        arg(spec, backend_path); arg(spec, "-p"); arg(spec, p);
    } else if b == "bwrap" {
        bwrap_spec(backend_path, dirs, m == NET, spec);
        bwrap_protect(prot, spec);
        if strict { bwrap_strict(cfg, dirs, prot, spec); git_safe = bwrap_git(cfg, dirs, spec); }
        enforced = true;
    } else {
        // Only the network is cut here. With --yes nobody approves a command, so file writes would be unchecked:
        // that needs the user's word.
        var weak: u8[>..] = [];
        if cfg.auto_approve && !(::env("JGOOSE_SANDBOX_UNSHARE", weak) && weak == "1") {
            warn.append("sandbox: bwrap not found, and the `unshare -rn` fallback does not restrict file writes, so with --yes shell commands are blocked. Install bubblewrap, or accept it with JGOOSE_SANDBOX_UNSHARE=1, or use --no-sandbox");
            blocked = true;
            sys::sandbox_set("", warn);
            return false;
        }
        arg(spec, backend_path); arg(spec, "-rn");
        warn.append("sandbox: bwrap not found, using `unshare -rn` (network only, file writes are not restricted)");
    }
    var h: u8[>..] = []; hint(cfg, m, h);
    sys::sandbox_set(spec, h);
    return true;
}

// Called by config::load: flag is the --sandbox/--no-sandbox choice (-1 none).
fn init(cfg: const jc::Config&, flag: i32) {
    var e:  u8[>..] = [];
    var em: i32     = -1;
    if ::env("JGOOSE_SANDBOX", e) && e.len > 0 { em = parse_mode(e); }
    let m = default_mode(flag, em, cfg.auto_approve);
    chosen = flag >= 0 || em >= 0;
    var warn: u8[>..] = [];
    apply(cfg, m, warn);
    if warn.len > 0 && !warned { warned = true; ::write_stderr(str(warn, "\n")); }
}

fn status(out: u8[>..]&) {
    let b = backend();
    out.append(str("sandbox: ", mode_name(mode), " | backend: ", b));
    if blocked { out.append(" | shell commands blocked"); return; }
    if mode == ON && b == "unshare" { out.append(" | writes: unrestricted | network: blocked"); return; }
    if mode == ON { out.append(" | writes: project dir, temp | network: blocked"); }
    if mode == NET { out.append(" | writes: project dir, temp | network: allowed"); }
}
