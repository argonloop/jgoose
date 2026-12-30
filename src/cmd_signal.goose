// Slash command of the Signal link: /signal. The connection itself is in src/signal.goose.
// run() returns a commands action code: 0 NONE (handled, output shown via ui::). help() appends "/help <name>" text,
// false if unknown.
namespace cmdsig;
import std;
import src.types;
import src.ui;
import src.tui_view;
import src.signal;

let NOTICE = "signal-cli makes its own TLS connections, and jgoose cannot enforce post-quantum key exchange for them. Version 0.14.10 on macOS used classical key exchange when tested on 2026-12-30. The connections jgoose makes itself are not affected.";

fn show_status() {
    var s: u8[>..] = []; sig::status(s);
    ui::info(s);
}

// /signal [on|off|status]
fn run(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, cmd: const u8[:], arg: const u8[:], prompt: u8[>..]&) -> i32 {
    let a = trim(arg);
    if a == "on" {
        // Plain mode blocks while it reads a line, so it could not take messages from the phone.
        if !tv::active { ui::error("/signal on needs the chat window (start jgoose without --plain)"); return 0; }
        if sig::state != sig::OFF { show_status(); return 0; }
        var err: u8[>..] = [];
        if !sig::start(cfg, err) {
            if find(err, "not linked") >= 0 { err.append("; run this in another terminal: jgoose signal link"); }
            ui::error(err);
            return 0;
        }
        ui::info(NOTICE);
        show_status();
        return 0;
    }
    if a == "off" {
        sig::stop();
        sig::last_err.clear();
        show_status();
        return 0;
    }
    if a.len > 0 && a != "status" { ui::error("usage: /signal on|off|status"); return 0; }
    sig::poll();   // the state may have changed since the last look
    show_status();
    return 0;
}

fn help(name: const u8[:], out: u8[>..]&) -> bool {
    guard name == "signal" else { return false; }
    out.append("/signal on|off|status\nConnect this session to Signal on your phone. One jgoose session can be connected at a time.\n\n");
    out.append("Link once, in another terminal: jgoose signal link\n");
    out.append("/signal on then creates a Signal group for this session, with only you in it, and sends a first message there.\n");
    out.append("Write your task in that group, for example: fix the tests. The same session uses the same group again.\n");
    out.append("If Signal refuses the group, write to Note to Self and start each message with \"g \". /signal status shows which one is used.\n");
    out.append("With JGOOSE_SIGNAL_OWNER set there is no group: write to jgoose's own number.\n");
    out.append("Messages sent before /signal on are ignored. Replies from jgoose start with 🪿.\n\n");
    out.append("A linked device can read new messages of the whole Signal account, and its keys are stored on this computer.\n");
    out.append(NOTICE);
    return true;
}
