// Slash commands of the models lane (O8, O9): /budget, /router, /local. OWNER: that lane only.
// run() returns a commands action code: 0 NONE (handled, output shown via ui::), 2 SEND (send `prompt`
// as a user message), 4 RELOAD_VIEW (history replaced). help() appends "/help <name>" text, false if unknown.
namespace cmdmd;
import std;
import src.types;
import src.ui;

fn run(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, cmd: const u8[:], arg: const u8[:], prompt: u8[>..]&) -> i32 {
    ui::error(str("/", cmd, " is not implemented yet"));
    return 0;
}

fn help(name: const u8[:], out: u8[>..]&) -> bool { return false; }
