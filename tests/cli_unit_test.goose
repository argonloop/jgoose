// Unit tests for src/cli_cmds.goose (offline parts of `jgoose ssh` and `jgoose hook`) and src/cli_pipe.goose.
import std;
import os;
import src.cli_cmds;
import src.cli_pipe;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }

fn plat(u: const u8[:]) -> u8[>..] { var o: u8[>..] = []; clicmd::platform(u, o); return o; }

fn main() {
    // ---- platform mapping ----
    check(plat("Darwin arm64\n") == "darwin-arm64", "darwin arm64");
    check(plat("Linux aarch64") == "linux-arm64", "linux aarch64 -> arm64");
    check(plat("Linux x86_64") == "linux-x64", "linux x86_64 -> x64");
    check(plat("FreeBSD amd64") == "FreeBSD-x64", "other os kept, amd64 -> x64");
    check(clicmd::same_platform("Darwin arm64", "Darwin arm64\n"), "same platform");
    check(!clicmd::same_platform("Darwin arm64", "Linux aarch64"), "darwin vs linux differ");
    check(!clicmd::same_platform("Linux x86_64", "Linux aarch64"), "arch differs");
    check(!clicmd::same_platform("", ""), "empty never matches");

    // ---- quoting ----
    var q: u8[>..] = []; clicmd::sq(q, "it's");
    check(q == "'it'\\''s'", "sq escapes single quotes");

    // ---- ssh command ----
    let argv: u8[..32][4] = ["jgoose", "ssh", "-p", "fix it's bug"];
    var c: u8[>..] = [];
    clicmd::ssh_command(c, "dev box", argv, 2, "");
    check(c == "ssh -t 'dev box' '$HOME/.jgoose/bin/jgoose '\\''-p'\\'' '\\''fix it'\\''\\'\\'''\\''s bug'\\'''", "ssh command quotes host and args twice");
    let k: u8[..32][2] = ["jgoose", "ssh"];
    var c2: u8[>..] = [];
    clicmd::ssh_command(c2, "h", k, 2, "");
    check(c2 == "ssh -t 'h' '$HOME/.jgoose/bin/jgoose'", "no key file without --forward-keys");
    // the name of the key file is what the host answered: only mktemp's "fwd." + 8 letters or digits is one
    check(clicmd::key_file_name("fwd.aB3dE6gH"), "a key file name as mktemp makes it");
    for bad in ["", "fwd.", "fwd.abcdefg", "fwd.abcdefghi", "xwd.abcdefgh", "fwd.abc/efgh", "fwd.abc efgh", "fwd.abc;efgh", "fwd.$(id)xxx", "fwd.`id`xxxx", "fwd.abcdefg\n", "fwd.abc'efgh", "fwd.abcd.fgh"] {
        check(!clicmd::key_file_name(bad), str("not a key file name: ", bad));
    }

    // the time the host keeps a key file: the variable of the tests shortens it and never lengthens it
    check(clicmd::key_ttl("") == clicmd::KEY_TTL_S && clicmd::key_ttl("2") == 2, "JGOOSE_SSH_KEY_TTL shortens the time a key file is kept");
    for v in ["301", "86400", "99999999999999999999", "0", "-5", "2; sleep 9", "2 3", "x"] {
        check(clicmd::key_ttl(v) == clicmd::KEY_TTL_S, str("it cannot lengthen the time or be anything but seconds: ", v));
    }

    // ---- hook script ----
    var hs: u8[>..] = []; clicmd::hook_script(hs, "/bin/jgoose", "review");
    check(find(hs, clicmd::HOOK_MARK) >= 0, "hook script carries the marker");
    check(find(hs, "git diff ") >= 0 && find(hs, "--no-ext-diff") >= 0 && find(hs, "--cached)") >= 0 && find(hs, "BLOCK*") >= 0, "hook pipes the plain staged diff, blocks on BLOCK");

    // ---- pipe attach ----
    var p: u8[>..] = []; p.append("review");
    clipipe::attach(p, "a\nb", false);
    check(p == "review\n\n<stdin>\na\nb\n</stdin>", "attach wraps stdin");
    var p2: u8[>..] = []; p2.append("x"); clipipe::attach(p2, "", false);
    check(p2 == "x", "empty stdin adds nothing");
    var p3: u8[>..] = []; clipipe::attach(p3, "z\n", true);
    check(find(p3, "truncated") >= 0, "truncation noted");

    if fails > 0 { exit(1); }
}
