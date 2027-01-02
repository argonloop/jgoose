// Slash commands of the sandbox lane (O5): /sandbox. OWNER: that lane only.
// run() returns a commands action code: 0 NONE (handled, output shown via ui::), 2 SEND (send `prompt`
// as a user message), 4 RELOAD_VIEW (history replaced). help() appends "/help <name>" text, false if unknown.
namespace cmdsb;
import std;
import src.types;
import src.ui;
import src.sandbox;

// /sandbox [on|off|net|status]: sets the shell-command sandbox mode for this session (children inherit it).
fn run(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, cmd: const u8[:], arg: const u8[:], prompt: u8[>..]&) -> i32 {
    let a = trim(arg);
    if a.len > 0 && a != "status" {
        let m = sandbox::parse_mode(a);
        if m < 0 { ui::error("usage: /sandbox on|off|net|status"); return 0; }
        var warn: u8[>..] = [];
        sandbox::apply(cfg, m, warn);
        sandbox::chosen = true;
        if warn.len > 0 { ui::error(warn); }
    }
    var s: u8[>..] = []; sandbox::status(s);
    ui::info(s);
    return 0;
}

fn help(name: const u8[:], out: u8[>..]&) -> bool {
    guard name == "sandbox" else { return false; }
    out.append("/sandbox on|off|net|status\n  on: shell commands may write only under the project dir and temp dirs (never the jgoose home), no network\n  net: same, network allowed   off: no sandbox   status: show mode and backend\n  After untrusted content was read (/guard): also no write to any .git, the git hooks folder or a git config file, no local sockets\n  Default: on with --yes, else off. Flags --sandbox/--no-sandbox, env JGOOSE_SANDBOX=on|off|net (inherited by subagents).");
    return true;
}
