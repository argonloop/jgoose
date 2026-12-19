// Full-screen chat window, modelled on jcode's TUI (upstream-ref/crates/jcode-tui).
// OWNER: tui-window lane. Keep `run` stable.
namespace tui;
import std;
import src.types;
import src.sys;
import src.ui;
import src.agent;
import src.session;
import src.commands;

// Runs the interactive window until the user quits. Saves the session after each turn.
fn run(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&) {
    ui::error("tui::run not implemented");
}
