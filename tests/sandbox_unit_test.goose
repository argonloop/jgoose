// Sandbox policy + profile generation, and (where a backend exists) real sandboxed sys::run calls.
import std;
import os;
import src.types;
import src.sys;
import src.config;
import src.sandbox;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }

fn has(s: const u8[:], sub: const u8[:]) -> bool { return find(s, sub) >= 0; }

// Is p in dir, with links resolved?
fn inside(p: const u8[:], dir: const u8[:]) -> bool {
    if p.len == 0 || dir.len == 0 { return false; }
    var a: u8[>..] = []; sandbox::add_dir(a, p);
    var b: u8[>..] = []; sandbox::add_dir(b, dir);
    return sandbox::below(trim(a), trim(b));
}

fn main() {
    check(sandbox::parse_mode("on") == sandbox::ON && sandbox::parse_mode(" net\n") == sandbox::NET
          && sandbox::parse_mode("off") == sandbox::OFF && sandbox::parse_mode("bogus") == -1, "parse_mode");
    check(sandbox::default_mode(-1, -1, false) == sandbox::OFF, "default off without --yes");
    check(sandbox::default_mode(-1, -1, true) == sandbox::ON, "default on with --yes");
    check(sandbox::default_mode(-1, sandbox::NET, true) == sandbox::NET, "env beats default");
    check(sandbox::default_mode(sandbox::OFF, sandbox::ON, true) == sandbox::OFF, "flag beats env");

    var p: u8[>..] = [];
    sandbox::profile("/w/proj\n/tmp\n/a\"b\n", false, p);
    check(has(p, "(deny file-write*)") && has(p, "(subpath \"/w/proj\")") && has(p, "(subpath \"/tmp\")"), "profile write dirs");
    check(has(p, "(subpath \"/a\\\"b\")"), "profile escapes quotes");
    check(has(p, "(deny network-outbound (remote ip))"), "profile denies network");
    var pn: u8[>..] = []; sandbox::profile("/w\n", true, pn);
    check(!has(pn, "network"), "net mode allows network");

    var b: u8[>..] = []; sandbox::bwrap_spec("/usr/bin/bwrap", "/w\n", false, b);
    check(has(b, "/usr/bin/bwrap\x00--ro-bind\x00/\x00/\x00") && has(b, "--bind\x00/w\x00/w\x00") && has(b, "--unshare-net\x00"), "bwrap spec");
    var bn: u8[>..] = []; sandbox::bwrap_spec("/usr/bin/bwrap", "/w\n", true, bn);
    check(!has(bn, "--unshare-net"), "bwrap net mode");

    // real enforcement through sys::run
    var cfg = config::new_config();
    var cwd: u8[>..] = []; sys::getcwd(cwd);
    var dir: u8[>..] = []; dir.append(cwd); dir.append("/build/sbtest");
    ::make_dir(str(cwd, "/build")); ::make_dir(dir);
    cfg.cwd.clear(); cfg.cwd.append(dir);
    var jh: u8[>..] = []; ::env("JGOOSE_HOME", jh); cfg.home.clear(); cfg.home.append(jh);
    // A backend prefix must never search PATH, even for an ordinary system command.
    var bare: u8[>..] = []; sandbox::arg(bare, "true");
    sys::sandbox_set(bare, "");
    var refused: u8[>..] = [];
    check(sys::run(":", dir, 5000, refused) == 127 && has(refused, "cannot start"), "bare sandbox executable refused");
    sys::sandbox_set("", "");

    var path: u8[>..] = []; ::env("PATH", path);
    sys::setenv("PATH", dir);
    let be = sandbox::backend();
    sys::setenv("PATH", path);
    print("backend with project-only PATH: ", be);
    if be == "none" {
        var w: u8[>..] = []; var o: u8[>..] = [];
        check(!sandbox::apply(cfg, sandbox::ON, w) && sys::run(":", dir, 5000, o) == 127
              && has(o, "shell commands are blocked"), "missing backend blocks shell");
        sandbox::apply(cfg, sandbox::OFF, w);
    } else {
        var tmp: u8[>..] = []; ::env("TMPDIR", tmp);
        sys::setenv("TMPDIR", "/usr");
        var w: u8[>..] = []; var o: u8[>..] = [];
        // Linux can also use /bin on non-merged systems.
        if starts_with(sandbox::backend_path, "/bin/") { sys::setenv("TMPDIR", "/bin"); }
        check(!sandbox::apply(cfg, sandbox::ON, w) && sys::run(":", dir, 5000, o) == 127
              && has(o, "shell commands are blocked"), "writable backend ancestor blocks shell");
        sys::setenv("TMPDIR", tmp);
        sandbox::apply(cfg, sandbox::OFF, w);
    }
    if be == "sandbox-exec" || be == "bwrap" {
        var w: u8[>..] = [];
        check(sandbox::apply(cfg, sandbox::ON, w), "apply on");
        var e: u8[>..] = []; ::env("JGOOSE_SANDBOX", e);
        check(e == "on", "env exported for children");
        var o: u8[>..] = [];
        sys::setenv("PATH", dir);
        check(sys::run("/usr/bin/touch inside.txt && echo made", dir, 10000, o) == 0 && has(o, "made"), "sandbox launch ignores project-only PATH");
        sys::setenv("PATH", path);
        var o2: u8[>..] = [];
        var hd: u8[>..] = []; ::env("HOME", hd);
        // the sandbox leaves the temp folders writable by design: a HOME in one of them is not outside
        var td: u8[>..] = []; ::env("TMPDIR", td);
        let temp_home = inside(hd, "/tmp") || inside(hd, td) || inside(hd, "/private/var/folders");
        if temp_home {
            print("ok   skip: write outside blocked with hint (HOME is in a temp folder)");
        } else {
            let rc = sys::run(str("touch '", hd, "/jgoose_sandbox_outside.txt'"), dir, 10000, o2);
            check(rc != 0 && has(o2, "[sandbox]") && has(o2, "/sandbox off"), "write outside blocked with hint");
        }
        var o3: u8[>..] = [];
        check(sys::run("git --version", dir, 10000, o3) == 0, "plain commands work");
        var o4: u8[>..] = [];
        check(sys::run("curl -sS -m 5 http://1.1.1.1/ >/dev/null", dir, 15000, o4) != 0, "network blocked");
        check(sandbox::apply(cfg, sandbox::NET, w), "apply net");
        var o6: u8[>..] = [];
        if temp_home {
            print("ok   skip: net mode still blocks writes (HOME is in a temp folder)");
        } else {
            check(sys::run(str("touch '", hd, "/jgoose_sandbox_outside.txt'"), dir, 10000, o6) != 0, "net mode still blocks writes");
        }
        sandbox::apply(cfg, sandbox::OFF, w);
        var o5: u8[>..] = [];
        check(sys::run("echo $JGOOSE_SANDBOX", dir, 10000, o5) == 0 && has(o5, "off"), "off exported");
    } else { print("ok   skip enforcement (no backend)"); }
    // The `unshare -rn` fallback only cuts the network. Unattended (--yes) that is not a sandbox to rely on.
    var bn0: u8[>..] = []; bn0.append(sandbox::backend_name); var bp0: u8[>..] = []; bp0.append(sandbox::backend_path);
    sandbox::backend_name.clear(); sandbox::backend_name.append("unshare");
    sandbox::backend_path.clear(); sandbox::backend_path.append("/usr/bin/unshare");
    var wu: u8[>..] = []; var ou: u8[>..] = [];
    cfg.auto_approve = true;
    sys::setenv("JGOOSE_SANDBOX_UNSHARE", "");   // an opt-in inherited from the shell must not decide this check
    check(!sandbox::apply(cfg, sandbox::ON, wu) && sandbox::blocked && has(wu, "JGOOSE_SANDBOX_UNSHARE=1")
          && sys::run(":", dir, 5000, ou) == 127, "--yes does not fall back to unshare");
    sys::setenv("JGOOSE_SANDBOX_UNSHARE", "1"); wu.clear();
    check(sandbox::apply(cfg, sandbox::ON, wu) && !sandbox::blocked && has(wu, "file writes are not restricted"), "unless the user opted in");
    sys::setenv("JGOOSE_SANDBOX_UNSHARE", ""); wu.clear();
    cfg.auto_approve = false;
    check(sandbox::apply(cfg, sandbox::ON, wu) && !sandbox::blocked, "with approval prompts the fallback stays");
    sandbox::apply(cfg, sandbox::OFF, wu);
    sandbox::backend_name.clear(); sandbox::backend_name.append(bn0); sandbox::backend_path.clear(); sandbox::backend_path.append(bp0);
    if fails > 0 { exit(1); }
}
