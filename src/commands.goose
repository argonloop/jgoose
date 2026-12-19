// Slash commands, ported from jcode (upstream-ref/crates/jcode-tui/src/tui/app/input_help.rs
// and commands*.rs). OWNER: slash-commands lane. Keep the signatures stable.
namespace commands;
import std;
import src.types;
import src.ui;

// What the caller (TUI or plain REPL) does after dispatch.
let NONE: i32 = 0;         // handled; output already shown via ui::info / ui::error
let QUIT: i32 = 1;         // exit jgoose
let SEND: i32 = 2;         // send `prompt` to the agent as a user message (e.g. /commit, /plan)
let CLEAR_VIEW: i32 = 3;   // /cls: clear the rendered transcript only
let RELOAD_VIEW: i32 = 4;  // history replaced (/clear, /resume, /rewind): re-render transcript from history
let SIDE: i32 = 5;         // /btw: ask `prompt` without keeping it in history

// line: the full input starting with '/'. May mutate cfg (/model) and history (/clear, /rewind, /resume).
// prompt: filled for SEND and SIDE.
fn dispatch(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, line: const u8[:], prompt: u8[>..]&) -> i32 {
    if line == "/quit" || line == "/exit" { return QUIT; }
    ui::error(str("unknown command: ", line, " (try /help)"));
    return NONE;
}

// Appends "name\tshort description\n" for every command, for TUI autocomplete.
fn list(out: u8[>..]&) {
    out.append("/help\tShow commands\n/quit\tExit jgoose\n");
}
