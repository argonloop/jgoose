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
var git_safe = false;   // strict mode can keep commands from planting something git runs later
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
fn profile_strict(cfg: const jc::Config&, net: bool, out: u8[>..]&) {
    out.append("(deny file-write* (regex #\"/\\.[gG][iI][tT](/|$)\") (regex #\"/[hH][eE][aA][dD]$\"))\n");
    var c: u8[>..] = []; add_dir(c, cfg.cwd);
    out.append("(deny file-write* (literal "); sbpl_str(out, trim(c)); out.append("))\n");
    if !net { out.append("(deny network*)\n"); }   // local sockets too: DNS, Docker, agents
    out.append("(deny lsopen)\n(deny appleevent-send)\n(deny job-creation)\n");
}
fn below(p: const u8[:], dir: const u8[:]) -> bool { return p == dir || (p.len > dir.len && starts_with(p, dir) && p[dir.len] == '/'); }

// bwrap can only protect paths that exist: the project's own .git. /run and /tmp hold sockets of services outside the
// sandbox (Docker, ssh-agent, X11), so a command gets empty ones; the project and an own temp dir are put back.
fn bwrap_strict(cfg: const jc::Config&, dirs: const u8[:], prot: const u8[:], out: u8[>..]&) {
    var c: u8[>..] = []; add_dir(c, cfg.cwd);
    let cwd = trim(c);
    arg(out, "--tmpfs"); arg(out, "/run");
    if cwd != "/tmp" {
        arg(out, "--tmpfs"); arg(out, "/tmp");
        each_split(dirs, '\n') { if it != "/tmp" && it != cwd && below(it, "/tmp") { arg(out, "--dir"); arg(out, it); } };
        if below(cwd, "/tmp") { arg(out, "--bind"); arg(out, cwd); arg(out, cwd); }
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
// Whether that is enough here. Submodules, and a project folder without its own .git directory, are not covered.
fn bwrap_covers(cfg: const jc::Config&) -> bool {
    return ::is_dir(str(cfg.cwd, "/.git")) && !::file_exists(str(cfg.cwd, "/.gitmodules"));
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
    if strict && backend() == "bwrap" { out.append(", with an empty /tmp for each command"); }
    if m == ON { out.append(", no network"); }
    out.append("). To allow it: /sandbox net (network) or /sandbox off, or restart with --no-sandbox or JGOOSE_SANDBOX=off.");
}

// Activates mode m for jc_run and exports it. Returns false (with a warning in warn) when no backend can enforce it.
fn apply(cfg: const jc::Config&, m: i32, warn: u8[>..]&) -> bool {
    mode = m; blocked = false; enforced = false; git_safe = false;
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
        if strict { profile_strict(cfg, m == NET, p); }
        enforced = true; git_safe = true;
        arg(spec, backend_path); arg(spec, "-p"); arg(spec, p);
    } else if b == "bwrap" {
        bwrap_spec(backend_path, dirs, m == NET, spec);
        bwrap_protect(prot, spec);
        if strict { bwrap_strict(cfg, dirs, prot, spec); }
        enforced = true; git_safe = bwrap_covers(cfg);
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
