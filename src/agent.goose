// The agent turn loop. OWNER: coordinator.
namespace agent;
import std;
import os;
import json;
import src.types;
import src.provider;
import src.tools;
import src.tools_path;
import src.ui;
import src.sys;
import src.agent_memory;
import src.config;
import src.undo;
import src.hooks;
import src.audit;
import src.mcp;
import src.mcp_load;
import src.agent_compact;
import src.subagent;
import src.session;
import src.inj;
import src.rules;
import src.proof;
import src.meta;
import src.tuned;

// Tools allowed for the rest of the session ("Yes, and don't ask again"), one name per line.
var allowed: u8[>..] = [];
// Output of '!cmd' lines, added to the next user message as context.
var pending_note: u8[>..] = [];

// The part that is the same for every project and model.
fn base_prompt(out: u8[>..]&) {
    out.append("You are jgoose, a helpful, proactive, persistent coding agent running in a terminal. ");
    out.append("Use the tools to inspect and change files and run commands. Be concise.");
    out.append(" For work with 3 or more steps, first record the steps with the todo tool, then set each one to in_progress when you start it and to completed when it is done.");
}

fn system_prompt(cfg: const jc::Config&, out: u8[>..]&) {
    base_prompt(out);
    tuned::load(cfg);
    if tuned::system.len > 0 { out.append(str("\n\n# For this project\n", tuned::system)); }
    out.append(str("\n\nYou are running as model `", cfg.model, "` via ", config::provider_label(cfg), ". "));
    out.append("If asked which model you are, answer with exactly this model id; do not guess a different version from memory.");
    amem::env_info(cfg, out);
    if cfg.mode == jc::MODE_PLAN {
        out.append("\n\n# Plan mode\nYou are in PLAN MODE (read-only). Do not modify files or run shell commands: write, edit, multiedit and bash are refused. ");
        out.append("Research the codebase with read-only tools (read, grep, glob, ls, webfetch), then present a concrete, ordered implementation plan and stop. The user will leave plan mode to let you implement it.");
    }
    amem::load(cfg, out);
}

fn is_allowed(name: const u8[:]) -> bool {
    var hit = false;
    each_split(allowed, '\n') { if it == name { hit = true; } };
    return hit;
}
// A grant is kept in two lists that are split again: `allowed` at newlines, the list for subagents at commas, and
// that one travels on a command line where its ends are trimmed. So what has a newline, a comma or a blank at an end
// cannot be a grant: it would be read back as something else. Nor can what a question could not show as it is
// (ui::visible would escape a part of it: a control, an invisible character, a byte that is not UTF-8): the user
// would allow one thing and read another. This is the one place that says so.
fn grantable(g: const u8[:]) -> bool {
    guard g.len > 0 && trim(g) == g && find(g, ",") < 0 else { return false; }
    var shown: u8[>..] = []; ui::visible(g, shown, true);
    return shown == g;
}
// Remembers the grant for this session and its subagents. False, with a word to the user, if it cannot be one.
fn allow(name: const u8[:]) -> bool {
    if !grantable(name) {
        var shown: u8[>..] = []; ui::visible(name, shown, true);
        ui::error(str("not remembered as allowed (a grant has no comma, line break, control or invisible character, and no blank at its ends): ", shown));
        return false;
    }
    if !is_allowed(name) { allowed.append(name); allowed.push('\n'); subagent::grants.append(name); subagent::grants.push(','); }
    return true;
}
fn allowed_list(out: u8[>..]&) { out.append(allowed); }
fn reset_allowed() { allowed.clear(); subagent::grants.clear(); }

fn mutating(name: const u8[:]) -> bool {
    return name == "bash" || tools::is_edit(name) || name == "subagent" || mcp::owns(name);
}
// The model writes the name of the tool it calls, and can write any. True if jgoose has a tool of that name: one of
// its own, or one that a started MCP server lists.
fn known(name: const u8[:]) -> bool {
    return tuned::is_tool(name) || name == "subagent" || (name == mcpload::NAME && mcpload::on()) || mcp::has(name);
}
fn is_edit(name: const u8[:]) -> bool { return tools::is_edit(name); }

// The grant that lets what approves an edit also approve the edit of an executable file. Given like the others:
// --allow, or an answer in the session.
let EXECUTABLES = "executables";
let GATE_RUN:    i32 = 0;   // go ahead
let GATE_REFUSE: i32 = 1;   // refused (plan mode): error result, turn continues
let GATE_DENY:   i32 = 2;   // user said no: error result, turn ends

// Permission check for one tool call. May ask the user via ui::choose. On refuse/deny, out holds the message.
fn gate(cfg: const jc::Config&, name: const u8[:], input: const u8[:], out: u8[>..]&) -> i32 {
    guard mutating(name) else { return gate_reach(cfg, name, input, out); }
    let mode = tv::live_mode(cfg);   // Shift+Tab during a turn counts from the next call on
    if mode == jc::MODE_PLAN {
        out.append(str("refused: jgoose is in plan mode (read-only), so '", name, "' is not allowed. Research with read-only tools and present a plan instead; the user will switch modes to implement it."));
        return GATE_REFUSE;
    }
    let held = inj::suspends(cfg, name);   // untrusted content was read: --yes and "don't ask again" do not count
    // An edit of a file that is executable changes a program that something may run (a git hook, a script). Nothing
    // that was said in advance covers that, only --allow executables: a person is asked, every time.
    var prog: u8[>..] = [];
    let exe = tools::program(cfg, name, input, is_allowed(EXECUTABLES), prog);
    if !exe && !held && (cfg.auto_approve || is_allowed(name)) { return GATE_RUN; }
    var cmd: u8[>..] = []; if name == "bash" { command_of(input, cmd); }
    if !held && rules::has(cfg, cmd) { return GATE_RUN; }
    if !exe && mode == jc::MODE_AUTO_EDIT && is_edit(name) { return GATE_RUN; }
    if cfg.headless && exe {
        var shown: u8[>..] = []; ui::visible(prog, shown, true);
        out.append(str("refused: '", name, "' would change ", shown, ", which is executable: a program that something may run, such as a script or a git hook. That needs a person's approval each time, whatever else is allowed, and this run is non-interactive. To allow it for a run, add --allow ", EXECUTABLES, "."));
        return GATE_REFUSE;
    }
    if cfg.headless && held {
        out.append(str("refused: this session has read untrusted content (", inj::source, "), so '", name, "' needs a person's approval and this run is non-interactive. "));
        out.append(if name == "bash" || name == "subagent" { "With --sandbox it runs where the sandbox can contain it. --no-guard turns this check off." } else { "--no-guard turns this check off." });
        return GATE_REFUSE;
    }
    if cfg.headless {   // nobody to ask: refuse this call, the model can continue with something else
        out.append(str("refused: '", name, "' needs approval and this run is non-interactive (no --yes, not in --allow)."));
        return GATE_REFUSE;
    }
    var s:    u8[>..] = []; ui::summarize(s, input);
    var body: u8[>..] = []; approval_text(name, input, s, body);
    show_full(name, body);
    if held { ui::info(str("guard: this session has read untrusted content (", inj::source, "). Check that this is something you asked for.")); }
    var shown: u8[>..] = []; ui::visible(prog, shown, true);
    if exe { ui::info(str(shown, " is executable: a program that something may run, such as a script or a git hook. Changing one is asked about each time.")); }
    let earned = !held && cmd.len > 0 && rules::streak(cfg, cmd) >= rules::EARNED;
    var opts: u8[>..] = []; opts.append("Yes, once\n");
    if held { opts.append("Yes, and trust this session again\n"); }
    else if exe { opts.append("Yes, and allow changing executable files this session\n"); }
    else { opts.append(str("Yes, and allow ALL ", name, if name == "bash" { " commands" } else { " calls" }, " this session\n")); }
    if earned { opts.append("Yes, always allow exactly this command in this project\n"); }
    opts.append("No, stop and tell jgoose what to change");
    // The chat window names the folder a command runs in. It is part of the title, so a command cannot fake it.
    var title: u8[>..] = [];
    if tv::active && name == "bash" {
        var folder: u8[>..] = []; tv::sanitize(tv::bn_cwd, folder);
        title.append("Run this command");
        var clean: u8[>..] = []; for ch in folder { if ch >= 32 { clean.push(ch); } }
        // The box shows w - 8 columns of its title: a long path loses its middle, never the folder itself.
        if clean.len > 0 { title.append(" in "); tv::trunc_path(title, clean, max(sys::term_size() % 65536 - 8 - 21, 12)); }
        title.push('?');
    } else { title.append(str("Allow ", name, if exe { " of an executable file?" } else { "?" })); }
    // The phone gets the folder in full: the title above can shorten it.
    var pq: u8[>..] = [];
    if name == "bash" { var dir: u8[>..] = []; ui::visible(cfg.cwd[..], dir, true); pq.append(str("Run this command in ", dir, "?")); }
    else { pq.append(str("Allow ", name, if exe { " of an executable file?" } else { "?" })); }
    if exe { pq.append(str("\n", shown, " is executable: a program that something may run, such as a script or a git hook.")); }
    if held { pq.append(str("\nWarning: this session has read untrusted content (", inj::source, "). Check that this is something you asked for.")); }
    let c = ui::choose(title, opts, body, pq, body);
    let last: i64 = if earned { 3 } else { 2 };
    if c >= 0 && c < last {
        rules::note(cfg, cmd, true);
        if exe { tools::approve_program(); }
        if c == 1 { if held { inj::trusted = true; inj::harden(cfg); } else { allow(if exe { EXECUTABLES } else { name }); } }
        if c == 2 { rules::add(cfg, cmd); ui::info("saved. /rules lists and removes saved commands"); }
        return GATE_RUN;
    }
    rules::note(cfg, cmd, false);
    out.append(str("user denied permission to run ", name, ". Wait for the user's instructions."));
    return GATE_DENY;
}

fn command_of(input: const u8[:], out: u8[>..]&) {
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(input, doc, dec);
    let c, ok = json::as_string(json::member(root, "command"));
    if ok { out.append(c); }
}

// Read-only tools run freely inside the project. Files outside it, web pages and web searches need a yes, because
// together they can carry private files away. Grants are stored as "read:<folder>", "webfetch:<site>" and "websearch".
// What is asked about (the path, the URL, the query) is the body of the question: all of it is in the box that takes
// the answer, however long it is and whatever line breaks it has, and the plain prompt prints all of it.
fn reach_allowed(kind: i32, scope: const u8[:], target: const u8[:]) -> bool {
    if kind == tools::REACH_SITE { return is_allowed("webfetch") || is_allowed(str("webfetch:", scope)); }
    var hit = is_allowed("read");
    each_split(allowed, '\n') { if starts_with(it, "read:/") && tpath::under(target, it[5..]) { hit = true; } };
    return hit;
}
fn gate_reach(cfg: const jc::Config&, name: const u8[:], input: const u8[:], out: u8[>..]&) -> i32 {
    var target: u8[>..] = []; var scope: u8[>..] = [];
    let kind = tools::reach(cfg, name, input, target, scope);
    // A search is asked about like a web page, from the first one on: the model writes the query, and text in a file
    // of the project is enough to get it to put another file's content there. A grant for sites is not one for it.
    let search = name == "websearch";
    if search && is_allowed(name) { return GATE_RUN; }
    if kind == tools::REACH_NONE || (cfg.auto_approve && !inj::active()) || (!search && reach_allowed(kind, scope, target)) { return GATE_RUN; }
    let site = kind == tools::REACH_SITE;
    if cfg.headless {
        out.append(str("refused: '", name, "'", if search { "" } else if site { " of a web page" } else { " outside the project" }, " needs approval and this run is non-interactive (", if inj::active() { "untrusted content was read, so --yes does not cover it; " } else { "no --yes, " }, "no --allow ", if search { "websearch" } else if site { "webfetch" } else { "read" }, ")."));
        return GATE_REFUSE;
    }
    let q = if search { str("Allow a web search?") } else if site { str("Allow webfetch from ", scope, "?") } else { str("Allow ", name, " outside the project?") };
    // a search is allowed as such: the grant is "websearch", not its site for webfetch
    var grant: u8[>..] = [];
    if search { grant.append(name); } else if scope.len > 0 { grant.append(str(if site { "webfetch:" } else { "read:" }, scope)); }
    let keep = grantable(grant);   // the answer that would remember it is offered only for what can be remembered
    var opts: u8[>..] = []; opts.append("Yes, once\n");
    if keep { opts.append(if search { str("Yes, and allow web searches this session\n") } else { str("Yes, and don't ask again for ", scope, " this session\n") }); }
    opts.append("No, stop and tell jgoose what to change");
    let c = ui::choose(q, opts, target, q, target);
    if c == 0 { return GATE_RUN; }
    if keep && c == 1 { allow(grant); return GATE_RUN; }
    out.append(str("user denied permission to run ", name, ". Wait for the user's instructions."));
    return GATE_DENY;
}

// One side of an edit, every line marked as in a diff. Nothing is left out: the user approves all of it.
fn marked(out: u8[>..]&, mark: const u8[:], text: const u8[:]) {
    guard text.len > 0 else { return; }
    each_split(text, '\n') { out.push('\n'); out.append(mark); out.append(it); };
}
// What the user is asked to approve, as ui::visible shows it: the whole command or MCP input, the lines an edit
// removes and adds, every task of a subagent call with its prompt (a child works on it with this session's
// permissions), or the short summary for other tools.
fn approval_text(name: const u8[:], input: const u8[:], short: const u8[:], out: u8[>..]&) {
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(input, doc, dec);
    var t: u8[>..] = [];
    if name == "bash" {
        let c, ok = json::as_string(json::member(root, "command"));
        t.append(if ok { c } else { input[..] });
    } else if mcp::owns(name) { t.append(input); }
    else if is_edit(name) {
        let path, has_path = json::as_string(json::member(root, "file_path"));
        t.append(if has_path { path } else { short[..] });
        let content, has_content = json::as_string(json::member(root, "content"));
        if has_content { marked(t, "+ ", content); }
        let all, _all = json::as_bool(json::member(root, "replace_all"));
        if all { t.append("\n(replaces every occurrence)"); }
        let old, has_old = json::as_string(json::member(root, "old_string"));
        if has_old { marked(t, "- ", old); }
        let new, has_new = json::as_string(json::member(root, "new_string"));
        if has_new { marked(t, "+ ", new); }
        let edits = json::member(root, "edits");
        if edits {
            json::each(edits) { e =>
                let every, _every = json::as_bool(json::member(e, "replace_all"));
                if every { t.append("\n(replaces every occurrence)"); }
                let a, ha = json::as_string(json::member(e, "old_string"));
                if ha { marked(t, "- ", a); }
                let b, hb = json::as_string(json::member(e, "new_string"));
                if hb { marked(t, "+ ", b); }
            };
        }
    } else if name == "subagent" {
        var n = 0;
        let tasks = json::member(root, "tasks");
        if tasks {
            json::each(tasks) { e =>
                n++;
                let d, _d = json::as_string(json::member(e, "description"));
                let p, _p = json::as_string(json::member(e, "prompt"));
                if n > 1 { t.push('\n'); }
                t.append(str("task ", n, ": ", d, "\n", p));
            };
        }
        if n == 0 { t.append(input); }   // not the shape the tool takes: it will say so, and this is what it gets
        let m, has_model = json::as_string(json::member(root, "model"));
        if has_model && n > 0 { t.append(str("\nmodel: ", m)); }
    } else { t.append(short); }
    ui::visible(t, out);
}

// The approval box shows the whole command or edit when it fits. When it does not, it can be moved in the box, and
// all of it is printed first as well, where it stays after the answer. Plain mode always prints it under the question.
fn show_full(name: const u8[:], body: const u8[:]) {
    guard tv::active && (name == "bash" || mcp::owns(name) || is_edit(name) || name == "subagent") else { return; }
    let sz = sys::term_size();
    tv::pk_body.clear(); tv::pk_body.append(body);
    var rows: u8[>..] = [];
    guard tv::body_rows(sz % 65536, rows) > tv::body_cap(sz / 65536) else { return; }
    ui::info(str(name, if is_edit(name) { " wants to change (" } else { " wants to run (" }, body.len, " bytes):\n", body));
}

// Tells the injection guard when a call brought in text from outside the project.
fn mark_untrusted(cfg: const jc::Config&, name: const u8[:], input: const u8[:]) {
    guard inj::source.len == 0 else { return; }
    if name == "subagent" { if subagent::untrusted { inj::mark(cfg, "subagent", true); } return; }
    if name == "bash" {
        var c: u8[>..] = []; command_of(input, c);
        if inj::fetches(c) && !inj::offline(cfg) { inj::mark(cfg, str("bash: ", c), true); }
        return;
    }
    var t: u8[>..] = []; var sc: u8[>..] = [];
    if tools::reached(cfg, name, input, t, sc) != tools::REACH_NONE { inj::mark(cfg, str(name, " ", t), true); }
    else if inj::external(name) { inj::mark(cfg, name, true); }
}

var admitted = false;   // the last call got past the gate and its hooks, so it ran
// tools::exec behind the permission gate. denied is set when the user said no (the turn should end).
fn exec_tool(cfg: const jc::Config&, name: const u8[:], input: const u8[:], out: u8[>..]&, denied: bool&) -> bool {
    admitted = false;
    // A name the model made up is answered first: nothing of it is asked about, shown or remembered. With the answer
    // "allow all its calls", a name such as "mcp__x\nwebsearch" would otherwise be kept as a grant for web searches.
    if !known(name) {
        out.append("unknown tool: "); out.append(name);
        tools::utf8_clean(out);
        // the audit log keeps the call, under the name as a question would show it (a log is read in a terminal too)
        let cut = tools::utf8_cut(name, 0, 100);
        var shown: u8[>..] = []; ui::visible(name[..cut], shown, true);
        if cut < name.len { shown.append("..."); }
        audit::record(cfg, shown, input, out, true);
        return false;
    }
    if mcp::owns(name) && mcpload::must_load(name, out) { return false; }   // before the gate: there is nothing to approve yet
    let g = gate(cfg, name, input, out);
    if g == GATE_DENY { denied = true; return false; }
    if g == GATE_REFUSE { return false; }
    var reason: u8[>..] = [];
    let allowed_by_hooks = hooks::pre_tool(cfg, name, input, reason);
    if hooks::warn.len > 0 { ui::error(hooks::warn); hooks::warn.clear(); }
    if !allowed_by_hooks { out.append(reason); return false; }
    admitted = true;
    tools::admit();   // hands the tool the path the gate judged: outside the project it opens nothing else
    let ok = tools::exec(cfg, name, input, out);
    mark_untrusted(cfg, name, input);
    hooks::post_tool(cfg, name, input, out, ok);
    if hooks::warn.len > 0 { ui::error(hooks::warn); hooks::warn.clear(); }
    tools::utf8_clean(out);   // whatever the tool, the server or the hook printed
    audit::record(cfg, name, input, out, !ok);   // O6 hash-chained audit log
    return ok;
}

// True when the last message is an assistant reply without any visible text.
// Every save of the conversation goes through here, so that a failed one is never silent.
var save_steps = true;     // save after every step of a turn (off for a turn whose messages are not kept)
var save_failed = false;   // the last save failed
fn save_session(cfg: const jc::Config&, history: const jc::Msg[:]) -> bool {
    let ok = session::save(cfg, history);
    if !ok && !save_failed && session::in_use {
        ui::error(str("session ", cfg.session_id, " is open in another jgoose, so this one does not save to it: this conversation will be lost when jgoose exits"));
    } else if !ok && !save_failed && session::no_lock {
        ui::error(str("session ", cfg.session_id, " cannot be locked (its .lock file cannot be opened), so it is not saved: this conversation will be lost when jgoose exits"));
    } else if !ok && !save_failed {   // once, not at every step
        ui::error(str("the session could not be saved under ", cfg.home, "/sessions: this conversation will be lost when jgoose exits"));
    }
    save_failed = !ok;
    return ok;
}

fn last_is_empty(history: const jc::Msg[:]) -> bool {
    var empty = false; var i = 0;
    for m in history { i++; guard i == history.len && m.role == jc::ASSISTANT; empty = true; for b in m.blocks { if b.kind == jc::TEXT && trim(b.text).len > 0 { empty = false; } } }
    return empty;
}

// Moves pending '!cmd' output into the last user message as an extra text block.
fn flush_note(history: jc::Msg[>..]&) {
    guard pending_note.len > 0 && history.len > 0 else { return; }
    var tmp: jc::Msg[>..] = [];
    var idx = 0;
    for m in history {
        idx++;
        if idx == history.len && m.role == jc::USER {
            var bs: jc::Block[>..] = [];
            bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: [], name: [], text: copy(pending_note) });
            for b in m.blocks { bs.push(copy(b)); }
            tmp.push(jc::Msg { role: jc::USER, blocks: copy(bs) });
        } else { tmp.push(copy(m)); }
    }
    history.clear();
    for m in tmp { history.push(copy(m)); }
    pending_note.clear();
}

// Input prefixes. Returns 0 if out_prompt should be sent to the model, 1 if handled locally.
//   !cmd   run a shell command in cfg.cwd, show output, keep it as context for the next turn
//   #note  append the note to ./JGOOSE.md
fn preprocess(cfg: const jc::Config&, line: const u8[:], out_prompt: u8[>..]&) -> i32 {
    let t = trim(line);
    if t.len > 1 && t[0] == '!' {
        let cmd = trim(t[1..]);
        var o: u8[>..] = [];
        let code = sys::run_user(cmd, cfg.cwd, 120000, o);
        if o.len > 30000 { o.resize(30000, 0); o.append("\n... (truncated)"); }
        var shown: u8[>..] = []; shown.append(str("$ ", cmd, "\n", trim_end(o)));
        if code != 0 { shown.append(str("\n[exit code ", code, "]")); }
        ui::info(shown);
        pending_note.append(str("<user-shell-command>\n$ ", cmd, "\n", trim_end(o), "\n[exit code ", code, "]\n</user-shell-command>\n"));
        return 1;
    }
    if t.len > 1 && t[0] == '#' && t[1] != '#' {
        let note = trim(t[1..]);
        var p: u8[>..] = []; tpath::norm(str(cfg.cwd, "/JGOOSE.md"), p);
        // The boundary of the file tools: a project can ship JGOOSE.md as a link, and the note must not follow it
        // out of the working directory. Read and written where the check found the file, not by name again.
        var root: u8[>..] = []; var rel: u8[>..] = []; var err: u8[>..] = [];
        guard tpath::check_write_at(cfg, p, root, rel, err) else { ui::error(err); return 1; }
        var data: u8[>..] = [];
        let was = sys::at_read(root, rel, data);
        if was == tpath::AT_ABSENT { data.append("# JGOOSE.md\n\nProject notes for jgoose.\n"); }
        else if was == tpath::AT_LINK { tpath::link_met(p, err); ui::error(err); return 1; }
        else if was != tpath::AT_OK { ui::error(str("cannot read ", p)); return 1; }
        if data.len > 0 && data[data.len - 1] != '\n' { data.push('\n'); }
        data.append("- "); data.append(note); data.push('\n');
        let w = sys::at_write(root, rel, data, 0);
        if w == tpath::AT_OK { ui::info(str("noted in ", p, ": ", note)); }
        else if w == tpath::AT_LINK { tpath::link_met(p, err); ui::error(err); }
        else { ui::error(str("cannot write ", p)); }
        return 1;
    }
    out_prompt.append(line);
    return 0;
}

let STEP_LIMIT: i64 = 100;
// Runs model turns until the assistant stops calling tools. Returns false on provider error.
var turn_denied: bool = false;   // the last turn ended because the user said no to a tool call
fn run_turn(cfg: const jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&) -> bool {
    turn_denied = false;
    var label: u8[>..] = [];
    var li = 0;
    for m in history { li++; guard li == history.len && m.role == jc::USER; for b in m.blocks { if b.kind == jc::TEXT && label.len == 0 { label.append(b.text); } } }
    undo::begin_turn(cfg, label);
    meta::begin(cfg, str(cfg.model, "@", config::provider_label(cfg)), proof::check, usage.cost_usd);
    inj::sync(cfg, history);
    proof::begin(cfg, label);   // also in plan mode: the user can leave it during the turn
    let ok = steps_loop(cfg, history, usage, label);
    meta::update(cfg, usage.cost_usd);
    return ok;
}

// Models often start long work without a task list. After this many tool calls in a turn without one, the model is
// reminded once, at the end of a tool result: that needs no extra request and does not count as a user message.
let REMIND_AFTER: i64 = 5;
let REMINDER = "\n\n[jgoose] No task list yet. If more than 2 steps are left, record them with the todo tool now and keep it current. Do not reply to this note.";

fn steps_loop(cfg: const jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, label: const u8[:]) -> bool {
    flush_note(history);
    var system: u8[>..] = []; system_prompt(cfg, system);
    mcpload::sync(history); mcpload::changed = false;
    var schema: u8[>..] = []; tools::schema_json(schema);
    var steps = 0;
    var limit = STEP_LIMIT;
    var calls = 0; var reminded = false;
    var overflowed = false;   // a full context was compacted once in this turn already
    var owed = tv::live_mode(cfg) != jc::MODE_PLAN || proof::carried(cfg);   // --until: a turn that only planned has nothing to check
    loop {
        steps++;
        if steps > limit {   // long tasks are normal: ask instead of dropping the turn
            if cfg.headless { ui::error(str("agent: step limit reached (", limit, ")")); return false; }
            let c = ui::choose(str("jgoose has taken ", limit, " steps in this turn. Keep going?"), "Yes, keep going\nNo, stop here", "",
                               str("jgoose has taken ", limit, " steps in this turn."), "Keep going?");
            if c != 0 { sys::tool_cancelled = true; ui::error(str("stopped after ", limit, " steps")); return false; }   // the user's choice, not a failure
            limit += STEP_LIMIT;
        }
        compact_stopped = false;
        maybe_compact(cfg, history, usage);
        if compact_stopped { ui::error("cancelled"); return false; }
        // Saved at every step, in every mode: a crash or a kill then loses one step at most, not the whole turn.
        if save_steps { save_session(cfg, history); }
        if cfg.headless { meta::update(cfg, usage.cost_usd); }   // an unattended run can continue after a crash
        if mcpload::changed { mcpload::changed = false; schema.clear(); tools::schema_json(schema); }
        var err: u8[>..] = [];
        ui::answer = true;
        var replied = provider::complete(cfg, system, schema, history, usage, err);
        // A window jgoose does not know (local models) or has wrong is found out here: compact once, then ask again.
        if !replied && !overflowed && !provider::stopped && context_overflow(err) {
            overflowed = true;
            ui::answer = false;   // the summary is jgoose's own request, not part of the reply
            let room = compact_overflow(cfg, history, usage, err);
            ui::answer = true;
            if room {
                err.clear();
                replied = provider::complete(cfg, system, schema, history, usage, err);
            }
        }
        ui::answer = false;
        guard replied else { ui::error(err); return false; }
        var results: jc::Block[>..] = [];
        var cancelled = false;
        var denied = false;
        var idx = 0;
        for m in history { idx++; guard idx == history.len; for b in m.blocks {
            guard b.kind == jc::TOOL_USE;
            var out: u8[>..] = [];
            var ok = false;
            if denied || cancelled {
                out.append("skipped: the user stopped this turn");
            } else if !known(b.name) {
                // No row of a call for a tool there is not: exec_tool answers the model, the user gets one line.
                ok = exec_tool(cfg, b.name, b.text, out, denied);
                let cut = tools::utf8_cut(b.name, 0, 100);
                var shown: u8[>..] = []; ui::visible(b.name[..cut], shown, true);
                ui::info(str("the model called a tool that does not exist: ", shown, if cut < b.name.len { "..." } else { "" }));
            } else {
                ui::tool_start(b.name, b.text);
                sys::tool_cancelled = false;
                subagent::parent_spent = usage.cost_usd;
                ok = exec_tool(cfg, b.name, b.text, out, denied);
                if subagent::spent > 0.0 { usage.cost_usd += subagent::spent; subagent::spent = 0.0; }   // children count against --budget
                ui::tool_end(b.name, out, !ok, tools::bash_exit);
                cancelled = sys::tool_cancelled;
                calls++;
                if admitted && mutating(b.name) { owed = true; }   // a failed command can have changed files too
                if !reminded && !cfg.headless && calls >= REMIND_AFTER {
                    reminded = true;
                    var list: u8[>..] = []; tools::todo_lines(list);
                    if list.len == 0 { out.append(REMINDER); }
                }
            }
            results.push(jc::Block { kind: jc::TOOL_RESULT, is_error: !ok, id: copy(b.id), name: copy(b.name), text: copy(out) });
        } }
        if results.len == 0 {
            if last_is_empty(history) {
                // Unattended, nobody reads the note: a caller must not take "no answer" for a finished task.
                if cfg.headless { ui::error("the model ended its turn with an empty reply"); return false; }
                ui::error("the model ended its turn with an empty reply; send a message to continue");
            }
            if proof::check.len == 0 || !owed { return true; }
            if tv::live_mode(cfg) == jc::MODE_PLAN {   // it runs a shell command, and unchecked work must not look finished
                proof::carry(cfg);
                ui::error(str("the check was not run (", proof::check, "): plan mode is on. Leave it with Shift+Tab and send a message to run the check"));
                return false;
            }
            if inj::suspends(cfg, "bash") {   // the model may have been talked into changing what the check runs
                var inp: u8[>..] = []; inp.push('{'); json::format_key(inp, "command"); json::format_string(inp, proof::check); inp.push('}');
                var no:  u8[>..] = [];
                if gate(cfg, "bash", inp, no) != GATE_RUN { ui::error(str("the check was not run (", proof::check, "): this session has read untrusted content. With --sandbox it runs contained; --no-guard turns this off")); return false; }
            }
            ui::info(str("checking: ", proof::check));
            var o: u8[>..] = []; var why: u8[>..] = [];
            let code = proof::run(cfg, o, why);
            if sys::run_cancelled() != 0 { sys::tool_cancelled = true; ui::error("cancelled"); return false; }
            if code == 0 {
                let bad = proof::write_receipt(cfg, proof::task, o, usage.cost_usd);
                ui::info(str("check passed (attempt ", proof::tries, ")", if proof::receipt.len > 0 { ", receipt: " } else { "" }, proof::receipt));
                if bad.len > 0 { ui::error(str("the check passed, but ", bad)); }
                return true;
            }
            if proof::tries >= proof::max_tries { ui::error(str("check still fails after ", proof::tries, " attempts (exit code ", code, "): ", proof::check)); return false; }
            ui::info(str("check failed (exit code ", code, "), attempt ", proof::tries, " of ", proof::max_tries));
            if inj::fetches(proof::check) && !inj::offline(cfg) { inj::mark(cfg, str("check: ", proof::check), true); }
            history.push(ctext_msg(jc::USER, why));
            continue;
        }
        history.push(jc::Msg { role: jc::USER, blocks: copy(results) });
        if cancelled { ui::error("cancelled"); return false; }   // Esc/Ctrl+C stops the whole turn
        if denied { turn_denied = true; ui::info("denied; tell jgoose what to do differently"); return true; }
    }
}
