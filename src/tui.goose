// Full-screen chat window, modelled on jcode's TUI (upstream-ref/crates/jcode-tui).
// OWNER: tui-window lane. Keep `run` stable. Rendering and terminal state live in tui_view.
namespace tui;
import std;
import os;
import src.types;
import src.sys;
import src.ui;
import src.agent;
import src.session;
import src.commands;
import src.tui_view;

let VERSION = "0.1.0";

var hist: u8[>..];        // sent inputs, each followed by 0x00
var hist_idx: i64 = -1;   // entry being shown while browsing, -1 = draft
var draft: u8[>..];

fn user_msg(text: const u8[:]) -> jc::Msg {
    var bs: jc::Block[>..] = [];
    bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: text });
    return jc::Msg { role: jc::USER, blocks: copy(bs) };
}

fn update_header(cfg: const jc::Config&, usage: const jc::Usage&) {
    var home: u8[>..] = []; ::env("HOME", home);
    var cwd: u8[>..] = [];
    if home.len > 0 && starts_with(cfg.cwd[..], home[..]) { cwd.push('~'); cwd.append(cfg.cwd[home.len..]); } else { cwd.append(cfg.cwd); }
    tv::set_header(str("jgoose ", VERSION, " · ", cfg.provider, "/", cfg.model, " · ", cfg.session_id,
        " · ↑", usage.input_tokens, " ↓", usage.output_tokens, " tok · ", cwd));
}

// Re-renders the transcript from history (resume, /clear, /rewind).
fn render_history(history: const jc::Msg[:]) {
    tv::clear_transcript();
    for m in history {
        for b in m.blocks {
            if b.kind == jc::TEXT { tv::add(if m.role == jc::USER { tv::K_USER } else { tv::K_TEXT }, b.text); }
            else if b.kind == jc::THINKING { tv::add(tv::K_THINK, b.text); }
            else if b.kind == jc::TOOL_USE { ui::tool_start(b.name, b.text); }
            else if b.kind == jc::TOOL_RESULT { ui::tool_end(b.name, b.text, b.is_error); }
        }
    }
}

fn hist_count() -> i64 { return count(hist) { c => c == 0 }; }
// Puts history entry i (0 = oldest) into out.
fn hist_get(i: i64, out: u8[>..]&) {
    var k = 0; var s = 0;
    for j in 0..hist.len { if hist[j] == 0 { if k == i { out.append(hist[s..j]); return; } k++; s = j + 1; } }
}
fn hist_push(s: const u8[:]) {
    var last: u8[>..] = []; let n = hist_count();
    if n > 0 { hist_get(n - 1, last); }
    if last != s { hist.append(s); hist.push(0); }
    hist_idx = -1;
}
// dir -1 older, +1 newer.
fn hist_nav(dir: i64) {
    let n = hist_count();
    guard n > 0;
    if hist_idx < 0 { guard dir < 0; draft.clear(); draft.append(tv::inp); hist_idx = n - 1; }
    else if dir < 0 { hist_idx = max(hist_idx - 1, 0); }
    else { hist_idx++; if hist_idx >= n { hist_idx = -1; tv::set_input(draft); return; } }
    var e: u8[>..] = []; hist_get(hist_idx, e); tv::set_input(e);
}

// One agent turn on `text`. keep=false (/btw) drops the exchange afterwards.
fn turn(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, text: const u8[:], keep: bool, echo: bool) {
    if echo { tv::add(tv::K_USER, text); }
    let n0 = history.len;
    history.push(user_msg(text));
    tv::busy = true; tv::scroll = 0; tv::draw();
    agent::run_turn(cfg, history, usage);
    tv::busy = false;
    if keep { session::save(cfg, history); return; }
    var kept: jc::Msg[>..] = [];
    var i = 0;
    for m in history { if i < n0 { kept.push(copy(m)); } i++; }
    history.clear();
    for m in kept { history.push(copy(m)); }
}

// Runs the interactive window until the user quits. Saves the session after each turn.
fn run(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&) {
    var cl: u8[>..] = []; commands::list(cl); tv::set_cmds(cl);
    tv::enter();
    render_history(history);
    tv::add(tv::K_INFO, str("jgoose ", VERSION, " · ", cfg.provider, "/", cfg.model, " · type /help for commands"));
    var armed = false;   // Ctrl+C pressed once on an empty composer
    var last_size = 0;
    loop {
        update_header(cfg, usage);
        tv::draw();
        last_size = sys::term_size();
        var k = tv::KEY_NONE;
        while k == tv::KEY_NONE {
            k = tv::read_key(200);
            let sz = sys::term_size();
            if sz != last_size { last_size = sz; tv::full_clear = true; tv::draw(); }
        }
        if k == tv::KEY_EOF { break; }
        if k != 3 { armed = false; tv::note.clear(); }
        var popup: u8[>..] = [];
        let has_pop = tv::selected(popup);

        if k == 3 {
            if tv::inp.len > 0 { tv::clear_input(); continue; }
            if armed { break; }
            armed = true; tv::note.clear(); tv::note.append("Press Ctrl+C again to quit");
            continue;
        }
        if k == 4 {
            if tv::inp.len == 0 { break; }
            tv::edit_key(tv::KEY_DEL); continue;
        }
        if k == tv::KEY_ESC { if has_pop { tv::clear_input(); } tv::scroll = 0; continue; }
        if k == 9 && !tv::pasting { if has_pop { tv::set_input(popup); } continue; }
        if k == tv::KEY_UP || k == tv::KEY_DOWN || k == tv::KEY_SHIFT_TAB {
            let dir = if k == tv::KEY_DOWN { 1 } else { -1 };
            if has_pop { tv::pop_sel += dir; continue; }
            if tv::multiline() && hist_idx < 0 { if tv::move_vert(dir) { continue; } }
            hist_nav(dir);
            continue;
        }
        if k == 13 && !tv::pasting {
            if has_pop && tv::inp[..] != popup[..] { tv::set_input(popup); }
            var text: u8[>..] = []; text.append(trim(tv::inp));
            guard text.len > 0 else { continue; }
            hist_push(text);
            tv::clear_input(); tv::scroll = 0;
            if text[0] == '/' {
                var p: u8[>..] = [];
                tv::add(tv::K_USER, text); tv::draw();
                let act = commands::dispatch(cfg, history, usage, text, p);
                if act == commands::QUIT { break; }
                if act == commands::CLEAR_VIEW { tv::clear_transcript(); }
                if act == commands::RELOAD_VIEW { render_history(history); }
                if act == commands::SEND { turn(cfg, history, usage, p, true, false); }
                if act == commands::SIDE { turn(cfg, history, usage, p, false, false); }
            } else {
                turn(cfg, history, usage, text, true, true);
            }
            continue;
        }
        tv::edit_key(k);
    }
    tv::leave();
}
