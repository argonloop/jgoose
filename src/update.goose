// `jgoose update`: replaces this binary the way it was installed. Homebrew updates its own copy; a copy from install.sh
// runs that installer again for the same folder; a source build is left to its owner. Nothing marks a binary that was copied
// out of its checkout, so it counts as an installer copy: the question says what replaces it.
namespace update;
import std;
import os;
import src.types;
import src.sys;
import src.config;
import src.pqcrypto;
import src.mcp_rpc;
import src.ui;

let URL = "https://raw.githubusercontent.com/argonloop/jgoose/master/install.sh";
let USAGE = "usage: jgoose update [--yes]\nUpdates jgoose the way it was installed: with Homebrew, or with install.sh into the same folder.\n";

let BREW:   i64 = 0;
let SCRIPT: i64 = 1;
let SOURCE: i64 = 2;
let OTHER:  i64 = 3;   // renamed, so the installer would put a second copy next to it

// The folder of the binary at exe (symlinks resolved), without the last slash.
fn folder(exe: const u8[:]) -> const u8[:] {
    var i: i64 = exe.len - 1;
    while i > 0 && exe[i] != '/' { i--; }
    return exe[0..max(i, 0)];
}
fn kind(exe: const u8[:]) -> i64 {
    if find(exe, "/Cellar/jgoose/") >= 0 { return BREW; }
    let dir = folder(exe);
    if ::file_exists(str(dir, "/jgoose.goose")) { return SOURCE; }
    return if exe[dir.len..] == "/jgoose" { SCRIPT } else { OTHER };
}

// The command a person can paste, for a copy in dir.
fn by_hand(dir: const u8[:], out: u8[>..]&) {
    out.append(str("curl -fsSL ", URL, " | JGOOSE_VERSION= JGOOSE_INSTALL_DIR=")); mcprpc::shell_quote(out, dir); out.append(" sh");
}

// `jgoose update the docs` stays a prompt.
fn ours(argv: const u8[:][:]) -> bool {
    for a in argv { if a != "--yes" && a != "-y" && a != "--help" && a != "-h" { return false; } }
    return true;
}

fn cli(argv: const u8[:][:]) -> i32 {
    var yes = false;
    for a in argv { if a == "--help" || a == "-h" { ::write_stdout(USAGE); return 0; } yes = true; }
    var exe: u8[>..] = []; sys::self_exe(exe);
    let k = kind(exe); let dir = folder(exe);
    ::write_stdout(str("jgoose ", jc::VERSION, " at ", exe, "\n")); ::flush_stdout();
    if k == BREW { return sys::system("brew update && brew upgrade argonloop/tap/jgoose"); }
    if k == SOURCE { ::write_stdout("This copy was built from source. Update it there: git pull && goose build jgoose.goose\n"); return 1; }
    var hand: u8[>..] = []; by_hand(dir, hand);
    if k == OTHER { ::write_stdout(str("This copy was renamed, so it cannot be replaced in place. To install the latest release next to it:\n  ", hand, "\n")); return 1; }
    guard sys::can_write(dir) != 0 else { ::write_stdout(str("You may not write to ", dir, ". Run the installer as a user who may:\n  ", hand, "\n")); return 1; }

    ::write_stdout("The installer downloads the latest release from github.com, which does not support post-quantum key exchange yet, so that download uses classical TLS. It holds nothing of yours, and its SHA-256 is checked.\n");
    ::flush_stdout();
    if !yes {
        guard sys::isatty(0) != 0 else { ::write_stdout("Nothing was changed. Run it with --yes to update without a question.\n"); return 1; }
        guard ui::confirm(str("Replace ", exe, " with the latest release?")) else { ::write_stdout("Nothing was changed.\n"); return 1; }
    }
    // The script itself comes over jgoose's own connection. JGOOSE_INSTALL_URL is for the tests.
    var url:  u8[>..] = []; if !::env("JGOOSE_INSTALL_URL", url) || url.len == 0 { url.clear(); url.append(URL); }
    var body: u8[>..] = [];
    let status = sys::http("GET", url, "", "", 30, body);
    guard status == 200 && body.len > 10 && body[0..9] == "#!/bin/sh" else {
        ::write_stderr(str("jgoose: cannot download the installer (", if status > 0 { str("HTTP ", status) } else { str(trim(body)) }, "). By hand:\n  ", hand, "\n"));
        return 1;
    }
    var cfg = config::new_config(); config::home_only(cfg); ::make_dir(cfg.home);
    // The script is run from here, so nobody else may be able to change it first.
    guard pq::native_mkdir_private(cfg.home, 1) == 0 else { ::write_stderr(str("jgoose: ", cfg.home, " is not a private folder of yours, so the installer is not run from it. By hand:\n  ", hand, "\n")); return 1; }
    let file = str(cfg.home, "/install-", sys::getpid(), ".sh");
    guard ::write_file_atomic(file, body) else { ::write_stderr(str("jgoose: cannot write ", file, "\n")); return 1; }
    var cmd: u8[>..] = []; cmd.append("JGOOSE_VERSION= JGOOSE_INSTALL_DIR="); mcprpc::shell_quote(cmd, dir); cmd.append(" sh "); mcprpc::shell_quote(cmd, file);
    let rc = sys::system(cmd);
    ::delete_file(file);
    if rc != 0 { ::write_stderr("jgoose: the installer failed. Check which version you have with jgoose --version\n"); return 1; }
    ::write_stdout("Restart open jgoose windows to use it.\n");
    return 0;
}
