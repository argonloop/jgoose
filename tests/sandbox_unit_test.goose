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

    var b: u8[>..] = []; sandbox::bwrap_spec("/w\n", false, b);
    check(has(b, "bwrap\x00--ro-bind\x00/\x00/\x00") && has(b, "--bind\x00/w\x00/w\x00") && has(b, "--unshare-net\x00"), "bwrap spec");
    var bn: u8[>..] = []; sandbox::bwrap_spec("/w\n", true, bn);
    check(!has(bn, "--unshare-net"), "bwrap net mode");

    // real enforcement through sys::run
    var cfg = config::new_config();
    var cwd: u8[>..] = []; sys::getcwd(cwd);
    var dir: u8[>..] = []; dir.append(cwd); dir.append("/build/sbtest");
    ::make_dir(str(cwd, "/build")); ::make_dir(dir);
    cfg.cwd.clear(); cfg.cwd.append(dir);
    var jh: u8[>..] = []; ::env("JGOOSE_HOME", jh); cfg.home.clear(); cfg.home.append(jh);
    let be = sandbox::backend();
    print("backend: ", be);
    if jh.len > 0 {
        var cf:   u8[>..] = [];
        var plat: u8[>..] = [];
        if sys::is_macos() != 0 { plat.append("macos"); } else { plat.append("linux"); }
        check(::read_file(str(jh, "/sandbox_backend"), cf) && has(cf, be) && has(cf, plat), "backend cached under JGOOSE_HOME");
    }
    if be == "sandbox-exec" || be == "bwrap" {
        var w: u8[>..] = [];
        check(sandbox::apply(cfg, sandbox::ON, w), "apply on");
        var e: u8[>..] = []; ::env("JGOOSE_SANDBOX", e);
        check(e == "on", "env exported for children");
        var o: u8[>..] = [];
        check(sys::run("touch inside.txt && echo made", dir, 10000, o) == 0 && has(o, "made"), "write inside cwd allowed");
        var o2: u8[>..] = [];
        var hd: u8[>..] = []; ::env("HOME", hd);
        let rc = sys::run(str("touch '", hd, "/jgoose_sandbox_outside.txt'"), dir, 10000, o2);
        check(rc != 0 && has(o2, "[sandbox]") && has(o2, "/sandbox off"), "write outside blocked with hint");
        var o3: u8[>..] = [];
        check(sys::run("git --version", dir, 10000, o3) == 0, "plain commands work");
        var o4: u8[>..] = [];
        check(sys::run("curl -sS -m 5 http://1.1.1.1/ >/dev/null", dir, 15000, o4) != 0, "network blocked");
        check(sandbox::apply(cfg, sandbox::NET, w), "apply net");
        var o6: u8[>..] = [];
        check(sys::run(str("touch '", hd, "/jgoose_sandbox_outside.txt'"), dir, 10000, o6) != 0, "net mode still blocks writes");
        sandbox::apply(cfg, sandbox::OFF, w);
        var o5: u8[>..] = [];
        check(sys::run("echo $JGOOSE_SANDBOX", dir, 10000, o5) == 0 && has(o5, "off"), "off exported");
    } else { print("ok   skip enforcement (no backend)"); }
    if fails > 0 { exit(1); }
}
