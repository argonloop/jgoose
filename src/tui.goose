// Full-screen chat window.
// OWNER: tui-window lane. Keep `run` stable. Rendering and terminal state live in tui_view.
namespace tui;
import std;
import os;
import src.types;
import src.config;
import src.sys;
import src.ui;
import src.agent;
import src.tools;
import src.session;
import src.commands;
import src.tui_view;
import src.tui_lanes;
import src.theme;
import src.look;
import src.tui_attach;
import src.pricing;
import src.hooks;
import src.mcp;

var hist:      u8[>..];   // sent inputs, each followed by 0x00
var hist_idx:  i64 = -1;  // entry being shown while browsing, -1 = draft
var draft:     u8[>..];
var hist_path: u8[>..];

fn user_msg(text: const u8[:]) -> jc::Msg {
    var bs: jc::Block[>..] = [];
    bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: text });
    return jc::Msg { role: jc::USER, blocks: copy(bs) };
}

fn short_cwd(cfg: const jc::Config&, out: u8[>..]&) {
    var home: u8[>..] = []; ::env("HOME", home);
    if home.len > 0 && starts_with(cfg.cwd[..], home[..]) && (cfg.cwd.len == home.len || cfg.cwd[home.len] == '/') { out.push('~'); out.append(cfg.cwd[home.len..]); } else { out.append(cfg.cwd); }
}

// Context estimate (~4 bytes per token) and footer state.
fn update_status(cfg: const jc::Config&, history: const jc::Msg[:], usage: const jc::Usage&) {
    var bytes = 0;
    for m in history { for b in m.blocks { bytes += b.text.len + b.name.len; } }
    tv::ctx_tokens = bytes / 4 + 3000;
    tv::model_label.clear(); tv::model_label.append(str(config::provider_label(cfg), " · ", cfg.model));
    tv::mode = cfg.mode;
    tv::ctx_win = pricing::context_window(cfg);
    if !tv::busy { tv::live = usage; }
    tv::todo.clear(); tools::todo_lines(tv::todo);
    var cwd: u8[>..] = []; short_cwd(cfg, cwd);
    tv::set_header(str("jgoose ", jc::VERSION, " · ", config::provider_label(cfg), " · ", cfg.model, " · ", cfg.session_id,
        " · ↑", usage.input_tokens, " ↓", usage.output_tokens, " tok · ", cwd));
}

fn banner(cfg: const jc::Config&) {
    var cwd: u8[>..] = []; short_cwd(cfg, cwd);
    let y = "\x1b[38;5;214m"; let d = "\x1b[2m"; let r = "\x1b[0m"; let b = "\x1b[1m";
    var t: u8[>..] = [];
    t.append(str(y, "   __     ", r, b, "jgoose", r, d, " v", jc::VERSION, r, "\n"));
    t.append(str(y, " >(o )___ ", r, d, "model ", r, "\x02\n"));   // \x02 = live model, kept current after /model
    t.append(str(y, "  ( ._> / ", r, d, "cwd   ", r, cwd, "\n"));
    t.append(str(y, "   `---'  ", r, d, "session ", cfg.session_id, r, "\n"));
    t.append("\n");
    t.append(str(d, "Tips:", r, "\n"));
    t.append(str(d, " · ", r, "@ to attach files, ! to run shell, # to save a memory", "\n"));
    t.append(str(d, " · ", r, "Shift+Tab cycles normal / accept edits / plan mode", "\n"));
    t.append(str(d, " · ", r, "Ctrl+R searches history, /resume picks a past session"));
    tv::bn_cwd.clear(); tv::bn_cwd.append(cwd);
    tv::bn_session.clear(); tv::bn_session.append(cfg.session_id);
    tv::add_raw(tv::K_BANNER, t);
}

// Re-renders the transcript from history (resume, /clear, /rewind).
fn render_history(history: const jc::Msg[:]) {
    tv::clear_transcript();
    tv::replaying = true;   // tools are not run again, so their rows get no duration
    for m in history {
        for b in m.blocks {
            if b.kind == jc::TEXT && m.role == jc::USER {
                let k = find(b.text, "\n\n<file path=");
                tv::add(tv::K_USER, if k >= 0 { b.text[..k] } else { b.text[..] });
            }
            else if b.kind == jc::TEXT { tv::add(tv::K_TEXT, b.text); }
            else if b.kind == jc::THINKING { tv::add(tv::K_THINK, b.text); }
            else if b.kind == jc::IMAGE { tv::add(tv::K_INFO, str("  [image: ", b.id, "]")); }
            else if b.kind == jc::TOOL_USE { ui::tool_start(b.name, b.text); }
            else if b.kind == jc::TOOL_RESULT { ui::tool_end(b.name, b.text, b.is_error); }
        }
    }
    tv::replaying = false;
}

// ---------- input history (persisted to <home>/history, entries 0-terminated) ----------

fn hist_count() -> i64 { return count(hist) { c => c == 0 }; }
// Puts history entry i (0 = oldest) into out.
fn hist_get(i: i64, out: u8[>..]&) {
    var k = 0; var s = 0;
    for j in 0..hist.len { if hist[j] == 0 { if k == i { out.append(hist[s..j]); return; } k++; s = j + 1; } }
}
fn hist_push(s: const u8[:]) {
    var last: u8[>..] = []; let n = hist_count();
    if n > 0 { hist_get(n - 1, last); }
    if last != s {
        hist.append(s); hist.push(0);
        if hist_path.len > 0 { var e: u8[>..] = []; e.append(s); e.push(0); ::append_file(hist_path, e); }
    }
    hist_idx = -1;
}
// dir -1 older, +1 newer.
fn hist_nav(dir: i64) {
    let n = hist_count();
    guard n > 0;
    if hist_idx < 0 { guard dir < 0 else { return; } draft.clear(); draft.append(tv::inp); hist_idx = n - 1; }
    else if dir < 0 { hist_idx = max(hist_idx - 1, 0); }
    else { hist_idx++; if hist_idx >= n { hist_idx = -1; tv::set_input(draft); return; } }
    var e: u8[>..] = []; hist_get(hist_idx, e); tv::set_input(e);
}
// Ctrl+R: searchable picker over history, newest first.
fn hist_search() {
    let n = hist_count();
    guard n > 0 else { tv::note.clear(); tv::note.append("no history yet"); return; }
    var items: u8[>..] = [];
    var i = n - 1;
    while i >= 0 { hist_get(i, items); items.push(0); i--; }
    let r = tv::pick("reverse history search", items, 0, true, false);
    guard r >= 0;
    var e: u8[>..] = []; hist_get(n - 1 - r, e); tv::set_input(e);
}

// ---------- turns ----------

// One agent turn on `text`. keep=false (/btw) drops the exchange afterwards.
fn turn(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, msg: const jc::Msg&, shown: const u8[:], keep: bool, echo: bool) {
    if echo { tv::add(tv::K_USER, shown); }
    let n0 = history.len;
    tools::todo_turn++;
    history.push(copy(msg));
    update_status(cfg, history, usage);
    tv::tok_in = tv::ctx_tokens; tv::tok_out = usage.output_tokens; tv::stream_bytes = 0; tv::turn_t0 = ::clock();
    tv::live = usage;
    tlane::turn_start();
    tv::busy = true; tv::scroll = 0; tv::draw();
    let finished = agent::run_turn(cfg, history, tv::live);
    usage = tv::live;
    tv::busy = false;
    tlane::turn_end((::clock() - tv::turn_t0) as i64, !finished);
    tv::lc_dirty = true;   // segments rendered as "live" (streaming reasoning) get their final form
    cfg.mode = tv::mode;   // Shift+Tab pressed during the turn
    if keep { session::save(cfg, history); return; }
    var kept: jc::Msg[>..] = [];
    var i = 0;
    for m in history { if i < n0 { kept.push(copy(m)); } i++; }
    history.clear();
    for m in kept { history.push(copy(m)); }
}

// /model with no argument: searchable picker over every model (all of OpenRouter + direct APIs).
fn model_picker(cfg: jc::Config&) {
    ui::info("loading model catalog…"); tv::draw();
    var items: u8[>..] = [];
    guard commands::model_items(cfg, items) else { ui::error("could not fetch the model catalog; use /model <id>"); return; }
    let n = count(items) { c => c == '\n' };
    let r = tv::pick(str("Select a model (", n, " available, current ", cfg.model, ") · type to search"), items, '\n', true, false);
    guard r >= 0;
    var spec: u8[>..] = [];
    var i = 0;
    each_split(items, '\n') { if i == r { let a, _b, _f = split_once(it, '\t'); spec.append(a); } i++; };
    commands::select_model(cfg, spec);
    tv::mode = cfg.mode;
}

// /themes with no argument: pick the colours, then the moving shape. The status line previews the highlighted one.
// Esc on the colours changes nothing, Esc on the shapes keeps the old shape.
fn theme_picker(cfg: jc::Config&) {
    let c0 = theme::color; let s0 = theme::shape;
    tv::turn_t0 = ::clock(); tlane::set_step("Running", "npm test");
    var rows: u8[>..] = []; theme::color_rows(rows);
    tv::pk_preview = 1;
    let c = tv::pick("Colors", rows, '\n', false, true);
    theme::color = if c >= 0 { c } else { c0 };
    if c >= 0 {
        rows.clear(); theme::shape_rows(rows);
        tv::pk_preview = 2;
        let s = tv::pick("Moving shape", rows, '\n', false, true);
        theme::shape = if s >= 0 { s } else { s0 };
    }
    tv::pk_preview = 0; tlane::set_step("", "");
    if c >= 0 { commands::save_theme(cfg); }
}

// /ui with no argument: pick the chat layout. The chat above the list redraws in the highlighted one; Esc keeps the old one.
fn ui_picker(cfg: jc::Config&) {
    let u0 = look::cur;
    var rows: u8[>..] = []; look::rows(rows);
    tv::pk_preview = 3;
    let u = tv::pick("Chat layout", rows, '\n', false, true);
    tv::pk_preview = 0;
    look::cur = if u >= 0 { u } else { u0 };
    if u >= 0 { commands::save_theme(cfg); } else { tv::draw(); }
}

// /resume with no argument: interactive session picker.
fn resume_picker(cfg: jc::Config&, history: jc::Msg[>..]&) {
    var l: u8[>..] = []; session::list(cfg, l);
    guard l.len > 0 else { ui::info("no saved sessions"); return; }
    let r = tv::pick("Resume a session", l, '\n', true, false);
    guard r >= 0;
    var id: u8[>..] = [];
    var i = 0;
    each_split(l, '\n') { if i == r { let a, _b, _f = split_once(it, '\t'); id.append(a); } i++; };
    var h: jc::Msg[>..] = []; var err: u8[>..] = [];
    guard session::load(cfg, id, h, err) else { ui::error(err); return; }
    history.clear();
    for m in h { history.push(copy(m)); }
    cfg.session_id.clear(); cfg.session_id.append(id);
    render_history(history);
    ui::info(str("resumed ", id, " (", history.len, " messages)"));
}

// Runs the interactive window until the user quits. Saves the session after each turn.
fn run(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&) {
    var cl: u8[>..] = []; commands::list(cl); commands::list_custom(cfg, cl); tv::set_cmds(cl);
    tv::files_root.clear(); tv::files_root.append(cfg.cwd);
    hist_path.clear(); hist_path.append(cfg.home); hist_path.append("/history");
    hist.clear(); ::read_file(hist_path, hist);
    if hist.len > 0 && hist[hist.len - 1] != 0 { hist.push(0); }
    tv::enter();
    render_history(history);
    if history.len == 0 { banner(cfg); }
    else { ui::info(str("jgoose ", jc::VERSION, " · ", config::provider_label(cfg), " · ", cfg.model, " · resumed ", cfg.session_id)); }
    var hn: u8[>..] = []; hooks::untrusted_notice(cfg, hn);
    if hn.len > 0 { ui::info(trim_end(hn)); }
    var mn: u8[>..] = []; mcp::untrusted_notice(cfg, mn);
    if mn.len > 0 { ui::info(mn); }
    var armed = false;   // Ctrl+C pressed once on an empty composer
    var last_size = 0;
    loop {
        update_status(cfg, history, usage);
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
        if k == 18 && !tv::pasting { hist_search(); continue; }
        if k == 22 && !tv::pasting {   // Ctrl+V: image from the clipboard
            let tag = att::paste_clipboard(cfg);
            if tag.len > 0 { tv::insert_str(tag); } else { tv::note.clear(); tv::note.append("no image on the clipboard"); }
            continue;
        }
        if k == tv::KEY_ESC { if has_pop { if tv::file_popup() { tv::insert(' '); } else { tv::clear_input(); } } tv::scroll = 0; continue; }
        if k == 9 && !tv::pasting { if has_pop { tv::accept_popup(); } continue; }
        if k == tv::KEY_SHIFT_TAB { tv::cycle_mode(); cfg.mode = tv::mode; continue; }
        if k == tv::KEY_UP || k == tv::KEY_DOWN {
            let dir = if k == tv::KEY_DOWN { 1 } else { -1 };
            if has_pop { tv::pop_sel += dir; continue; }
            if tv::multiline() && hist_idx < 0 { if tv::move_vert(dir) { continue; } }
            hist_nav(dir);
            continue;
        }
        if k == 13 && !tv::pasting {
            if has_pop && tv::file_popup() { tv::accept_popup(); continue; }
            if has_pop && tv::inp[..] != popup[..] { tv::set_input(popup); }
            var shown: u8[>..] = []; shown.append(trim(tv::inp));
            guard shown.len > 0 else { continue; }
            hist_push(shown);
            tv::clear_input(); tv::scroll = 0;
            var text: u8[>..] = []; tv::expand_pastes(shown, text);
            if text[0] == '/' {
                if trim(text) == "/resume" { tv::add(tv::K_USER, shown); resume_picker(cfg, history); continue; }
                if trim(text) == "/ui" { tv::add(tv::K_USER, shown); ui_picker(cfg); continue; }
                if trim(text) == "/themes" || trim(text) == "/theme" { tv::add(tv::K_USER, shown); theme_picker(cfg); continue; }
                if trim(text) == "/model" { tv::add(tv::K_USER, shown); model_picker(cfg); update_status(cfg, history, usage); continue; }
                var p: u8[>..] = [];
                tv::add(tv::K_USER, shown); tv::draw();
                let act = commands::dispatch(cfg, history, usage, text, p);
                tv::mode = cfg.mode;
                if act == commands::QUIT { break; }
                if act == commands::CLEAR_VIEW { tv::clear_transcript(); }
                if act == commands::RELOAD_VIEW { render_history(history); }
                if act == commands::SEND { let um = user_msg(p); turn(cfg, history, usage, um, p, true, false); }
                if act == commands::SIDE { let um = user_msg(p); turn(cfg, history, usage, um, p, false, false); }
            } else {
                var p: u8[>..] = [];
                tv::add(tv::K_USER, shown); tv::draw();
                if agent::preprocess(cfg, text, p) == 1 { continue; }
                var notes: u8[>..] = [];
                let msg = att::build(cfg, p, notes);
                if notes.len > 0 { ui::error(trim_end(notes)); }
                var nimg = 0; for b in msg.blocks { if b.kind == jc::IMAGE { nimg++; } }
                if nimg > 0 { ui::info(str("  attached ", nimg, " image", if nimg > 1 { "s" } else { "" })); }
                turn(cfg, history, usage, msg, shown, true, false);
            }
            continue;
        }
        tv::edit_key(k);
    }
    tv::leave();
}
