// Full-screen chat window.
// OWNER: tui-window lane. Keep `run` stable. Rendering and terminal state live in tui_view.
namespace tui;
import std;
import os;
import src.types;
import src.config;
import src.sys;
import src.gitinfo;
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
import src.signal;

var hist:      u8[>..];   // sent inputs, each followed by 0x00
var hist_idx:  i64 = -1;  // entry being shown while browsing, -1 = draft
var draft:     u8[>..];
var hist_path: u8[>..];

fn user_msg(text: const u8[:]) -> jc::Msg { return agent::ctext_msg(jc::USER, text); }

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

// Takes the oldest message queued during a turn. False when there is none.
fn next_queued(out: u8[>..]&) -> bool {
    guard tv::queued.len > 0 else { return false; }
    var i = 0;
    while tv::queued[i] != 0 { i++; }   // every message ends with 0x00
    out.append(tv::queued[..i]);
    var rest: u8[>..] = []; rest.append(tv::queued[i + 1..]);
    tv::queued.clear(); tv::queued.append(rest);
    return true;
}
// Puts queued messages back into the composer, before what is being typed there.
fn unqueue() {
    guard tv::queued.len > 0;
    var t: u8[>..] = [];
    for c in tv::queued { t.push(if c == 0 { '\n' } else { c }); }
    if tv::inp.len > 0 { t.append(tv::inp); } else { t.pop(); }   // no line break after the last message
    tv::queued.clear();
    let back = tv::inp.len - tv::cur;   // the cursor stays where it is in the draft
    tv::set_input(t); tv::cur -= back;
    tv::note.clear(); tv::note.append("Queued text not sent");
}

// One agent turn on `msg`. keep=false (/btw) drops the exchange afterwards.
fn turn(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, msg: const jc::Msg&, keep: bool) {
    let n0 = history.len;
    tools::todo_turn++;
    history.push(copy(msg));
    update_status(cfg, history, usage);
    tv::tok_in = tv::ctx_tokens; tv::tok_out = usage.output_tokens; tv::stream_bytes = 0; tv::turn_t0 = ::clock();
    tv::live = usage;
    tlane::turn_start();
    sys::tool_cancelled = false; tv::turn_failed = false;   // a cancel of an earlier turn must not hide an error of this one
    tv::busy = true; tv::scroll = 0; tv::draw();
    sig::stop_asked = false; sig::working = true;
    agent::save_steps = keep;   // a side question is taken out of the history again below
    let finished = agent::run_turn(cfg, history, tv::live);
    agent::save_steps = true;
    tv::turn_failed = !finished && !sys::tool_cancelled;   // stopped by the user is not failed
    usage = tv::live;
    tv::busy = false;
    sig::working = false; sig::stop_asked = false;   // a stop that came too late must not end the next turn
    refresh_location(cfg);
    tlane::turn_end((::clock() - tv::turn_t0) as i64, if tv::turn_failed { tlane::FAILED } else if !finished { tlane::STOPPED } else if agent::turn_denied { tlane::DENIED } else { tlane::DONE });
    tv::lc_dirty = true;   // segments rendered as "live" (streaming reasoning) get their final form
    cfg.mode = tv::mode;   // Shift+Tab pressed during the turn
    // Queued messages were written for a turn that completes. After a cancel, an error or a denied tool call (the
    // history then ends with tool results, not with a reply) or an empty reply the user decides again.
    var answered = false;
    for m in history { answered = m.role != jc::USER; }
    if !finished || !answered || agent::last_is_empty(history) { unqueue(); }
    if keep { agent::save_session(cfg, history); return; }
    var kept: jc::Msg[>..] = [];
    var i = 0;
    for m in history { if i < n0 { kept.push(copy(m)); } i++; }
    history.clear();
    for m in kept { history.push(copy(m)); }
}

// Sends one message that is not a slash command: !shell and #memory lines are handled here, the rest starts a turn.
fn send(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, text: const u8[:]) {
    var p: u8[>..] = [];
    tv::draw();
    if agent::preprocess(cfg, text, p) == 1 { return; }
    var notes: u8[>..] = [];
    let msg = att::build(cfg, p, notes);
    if notes.len > 0 { ui::error(trim_end(notes)); }
    var nimg = 0; for b in msg.blocks { if b.kind == jc::IMAGE { nimg++; } }
    if nimg > 0 { ui::info(str("  attached ", nimg, " image", if nimg > 1 { "s" } else { "" })); }
    turn(cfg, history, usage, msg, true);
}

// ---------- Signal ----------

var sig_seen: i32 = 0;   // the link state last shown in the chat

// Moves the link to the open session after /clear, /resume or the session picker. Only between turns. Also while the
// link is still connecting and with an owner: prompts waiting for the old session are dropped then too.
fn phone_follow(cfg: const jc::Config&) {
    guard sig::state != sig::OFF && sig::sid != cfg.session_id else { return; }
    sig::follow(cfg);
    sig_seen = -1;   // phone_poll shows the new chat, or why the link broke
}

// Reads new messages from the phone and shows when the link comes up or breaks. Only between turns.
fn phone_poll(cfg: const jc::Config&) {
    sig::poll();
    phone_follow(cfg);   // also here: the session can change while a group is still being created
    guard sig::state != sig_seen else { return; }
    sig_seen = sig::state;
    if sig::state == sig::ON { var s: u8[>..] = []; sig::status(s); ui::info(s); }
    else if sig::state == sig::OFF && sig::last_err.len > 0 { ui::error(str("Signal: ", sig::last_err)); }
}

// The last error row the transcript got after byte mark.
fn last_error(mark: i64, out: u8[>..]&) {
    guard tv::tr.len > mark else { return; }
    var seg: u8[>..] = [];   // one row as stored: 0x01, kind, text
    for c in tv::tr[mark..] {
        if c == 1 {
            if seg.len > 2 && seg[1] == tv::K_ERR { out.clear(); out.append(seg[2..]); }
            seg.clear();
        }
        seg.push(c);
    }
    if seg.len > 2 && seg[1] == tv::K_ERR { out.clear(); out.append(seg[2..]); }
}

// Runs one prompt from the phone and sends the outcome back. The text goes to the model as it is: no !shell, no
// #memory, and @file attaches nothing, because on the laptop that reads any file without asking.
fn phone_turn(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, text: const u8[:]) {
    tv::add(tv::K_USER, str("[Signal] ", text));
    let mark = tv::tr.len;
    let um = user_msg(text);
    sig::from_phone = true;   // approval questions of this turn also go to the phone
    turn(cfg, history, usage, um, true);
    sig::from_phone = false;
    var reply: u8[>..] = [];
    if tv::turn_failed {
        var e: u8[>..] = []; last_error(mark, e);
        reply.append("Failed"); if e.len > 0 { reply.append(": "); reply.append(e); }
    } else if agent::turn_denied { reply.append("Stopped: a tool call was denied."); }
    else if sys::tool_cancelled { reply.append("Stopped."); }
    else if agent::last_is_empty(history) {   // the turn counts as finished, but the chat shows an error
        var e: u8[>..] = []; last_error(mark, e);
        reply.append("Failed: "); reply.append(if e.len > 0 { e[..] } else { "the model ended its turn with an empty reply" });
    }
    else {
        for m in history {   // the text of the last message
            reply.clear();
            if m.role == jc::ASSISTANT { for b in m.blocks { if b.kind == jc::TEXT { reply.append(b.text); } } }
        }
        if trim(reply).len == 0 { reply.clear(); reply.append("Done, without a text answer."); }
    }
    if !sig::send(reply) { ui::error("the answer was not sent to the phone: Signal is not connected"); }
}

// /model with no argument: searchable picker, direct models (Claude account, local, Anthropic, OpenAI) first, then OpenRouter.
fn model_picker(cfg: jc::Config&) {
    ui::info("loading model catalog…"); tv::draw();
    var items: u8[>..] = [];
    guard commands::model_items(cfg, items) else { ui::error("could not fetch the model catalog; use /model <id>"); return; }
    let n = count(items) { c => c == '\n' };
    var direct = 0;
    each_split(items, '\n') { if it.len > 0 && find(it, "@openrouter\t") < 0 { direct++; } };
    let r = tv::pick(str("Select a model (", direct, " direct first, then ", n - direct, " OpenRouter; current ", cfg.model, ") · type to search"), items, '\n', true, false);
    guard r >= 0;
    var spec: u8[>..] = [];
    var i = 0;
    each_split(items, '\n') { if i == r { let a, _b, _f = split_once(it, '\t'); spec.append(a); } i++; };
    commands::select_model(cfg, spec);
    tv::mode = cfg.mode;
}

// Preview a complete workspace, including its palette and activity indicator.
fn ui_picker(cfg: jc::Config&) {
    let old = look::workspace; let layout = look::cur;
    let color = theme::color; let shape = theme::shape; let light = theme::light;
    var rows: u8[>..] = []; look::rows(rows);
    tv::pk_preview = true;
    let n = tv::pick("Workspace", rows, '\n', false, true);
    tv::pk_preview = false;
    if n < 0 {
        look::workspace = old; look::cur = layout; theme::color = color; theme::shape = shape; theme::light = light;
    } else { look::apply(n + 1); commands::save_theme(cfg); }
    tv::draw();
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
    guard session::resume(cfg, id, h, err) else { ui::error(err); return; }
    history.clear();
    for m in h { history.push(copy(m)); }
    cfg.session_id.clear(); cfg.session_id.append(id);
    render_history(history);
    ui::info(str("resumed ", id, " (", history.len, " messages)"));
}

fn refresh_location(cfg: const jc::Config&) {
    tv::bn_cwd.clear(); short_cwd(cfg, tv::bn_cwd);
    tv::branch.clear(); gitinfo::branch_of(cfg.cwd, tv::branch);
}

// Runs the interactive window until the user quits. Saves the session after each turn.
fn run(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&) {
    var cl: u8[>..] = []; commands::list(cl); commands::list_custom(cfg, cl); tv::set_cmds(cl);
    tv::files_root.clear(); tv::files_root.append(cfg.cwd);
    hist_path.clear(); hist_path.append(cfg.home); hist_path.append("/history");
    hist.clear(); ::read_file(hist_path, hist);
    if hist.len > 0 && hist[hist.len - 1] != 0 { hist.push(0); }
    refresh_location(cfg);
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
        phone_follow(cfg);   // before sig::next: messages for the old session must not run in this one
        var waiting: u8[>..] = [];
        if next_queued(waiting) {   // the composer is left alone: it may hold the next message
            hist_push(waiting);
            tv::add(tv::K_USER, waiting);
            var full: u8[>..] = []; tv::expand_pastes(waiting, full);
            send(cfg, history, usage, full);
            continue;
        }
        var phone: u8[>..] = [];
        if !tv::pasting && sig::next(phone) { phone_turn(cfg, history, usage, phone); continue; }
        tv::draw();
        last_size = sys::term_size();
        var k = tv::KEY_NONE;
        while k == tv::KEY_NONE {
            k = tv::read_key(200);
            let sz = sys::term_size();
            if sz != last_size { last_size = sz; tv::full_clear = true; tv::draw(); }
            phone_poll(cfg);
            if k == tv::KEY_NONE && !tv::pasting && sig::inbox.len > 0 { break; }
        }
        if k == tv::KEY_NONE { continue; }   // a message from the phone is waiting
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
            if tv::edit_key(k) { continue; }   // Swarm: selects an agent during a turn
            if tv::multiline() && hist_idx < 0 { if tv::move_vert(dir) { continue; } }
            hist_nav(dir);
            continue;
        }
        if k == 13 && !tv::pasting {
            if has_pop && tv::file_popup() { tv::accept_popup(); continue; }
            if has_pop && tv::inp[..] != popup[..] {
                tv::set_input(popup);
                if commands::completes_first(popup) {   // too costly to run on a slip: the next Enter runs it
                    tv::pop_sel = 0;   // the completed name is the first match now
                    tv::note.clear(); tv::note.append(str("Enter again to run ", popup));
                    continue;
                }
            }
            var shown: u8[>..] = []; shown.append(trim(tv::inp));
            guard shown.len > 0 else { continue; }
            hist_push(shown);
            tv::clear_input(); tv::scroll = 0;
            var text: u8[>..] = []; tv::expand_pastes(shown, text);
            let tc = trim(text);
            let th, trest, _ts = split_once(tc, ' ');
            let tcmd = if th.len > 0 && th[0] == '/' { commands::alias_of(th[1..th.len]) } else { "" };
            let bare = trim(trest).len == 0;
            if tcmd != "ui" { tv::add(tv::K_USER, shown); }   // /ui leaves no row in the chat
            if text[0] == '/' {
                if tc == "/resume" { resume_picker(cfg, history); continue; }
                if tcmd == "ui" && bare { ui_picker(cfg); continue; }
                if tcmd == "model" && bare { model_picker(cfg); update_status(cfg, history, usage); continue; }
                var p: u8[>..] = [];
                tv::draw();
                let before = tv::last_total;
                let mark = tv::tr.len;   // rows from here on come from the command
                let act = commands::dispatch(cfg, history, usage, text, p);
                tv::mode = cfg.mode;
                // The command list is longer than most windows: open it at its first line, not its last.
                if trim(text) == "/help" || trim(text) == "/?" { tv::scroll = max(tv::last_total - tv::d_rows - before, 0); }
                if act == commands::QUIT { break; }
                if act == commands::CLEAR_VIEW { tv::clear_transcript(); }
                if act == commands::RELOAD_VIEW {
                    // The reload clears the transcript, so the command's last message (what it did) is added again below it.
                    var told: u8[>..] = [];   // one row as stored: 0x01, kind, text
                    if tv::tr.len > mark { for c in tv::tr[mark..] { if c == 1 { told.clear(); } told.push(c); } }
                    render_history(history);
                    if told.len > 2 { tv::add(told[1], told[2..]); }
                }
                if act == commands::SEND { let um = user_msg(p); turn(cfg, history, usage, um, true); }
                if act == commands::SIDE { let um = user_msg(p); turn(cfg, history, usage, um, false); }
            } else {
                send(cfg, history, usage, text);
            }
            continue;
        }
        tv::edit_key(k);
    }
    tv::leave();
    sig::stop();
}
