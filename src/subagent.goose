// Subagents: parallel child jgoose processes. OWNER: mcp-subagents lane. Keep signatures stable.
namespace subagent;
import std;
import os;
import json;
import src.types;
import src.sys;
import src.ui;
import src.config;
import src.router;
import src.mcp_rpc;
import src.pqcrypto;
import src.tui_view;

let MAX_TASKS:    i64         = 64;
let DEF_PARALLEL: i64         = 12;
let MAX_PARALLEL: i64         = 24;
let CMD_CAP:      i64         = 65536;
let TIMEOUT_S:    f64         = 600.0;
let OUT_CAP:      i64         = 200000;
let LOG_CAP:      i64         = 1048576;   // bytes of a child's log that are looked at
let MAX_EVENTS:   i64         = 8;         // recent tool calls kept per child
let EVENT_CAP:    i64         = 160;       // bytes of one tool call
let INSTRUCTION:  const u8[:] = "\n\nYou are a subagent running non-interactively. Work autonomously to complete the task without asking questions. End with a concise report of what you did and found.";

// Comma-separated tools the user allowed for this session (kept in sync by agent::allow); children inherit them.
var grants: u8[>..] = [];

// True when a child of the last call had read untrusted content (its report may carry instructions).
var untrusted = false;

// Test hook: when non-empty, used instead of self_exe.
var exe_override: u8[>..] = [];

struct Child { h: i32, started: bool, done: bool, timed_out: bool, is_err: bool, code: i32, t0: f64, t1: f64, cost: f64,
               ntools: i64, log: u8[..1200], acts: u8[..1600],   // tool calls so far, stderr log (empty: none), recent calls
               desc: u8[..256], cmd: u8[..65536], prompt: u8[..65536], out: u8[..200000] }   // prompt: the task, for the child's stdin

// Appends ",{tool}" for the "subagent" tool (Anthropic tool shape).
fn schema_json(out: u8[>..]&) {
    out.append(",{\"name\":\"subagent\",\"description\":");
    json::format_string(out, "Run 1-64 independent tasks in parallel (at most 12 at once by default, the rest queue), each in its own autonomous child agent (same working directory and the same permission mode as you; actions that would need user approval are refused in the child). Each child gets only its prompt, so make prompts self-contained. Returns each task's final report, error status and cost.");
    out.append(""","input_schema":{"type":"object","properties":{"tasks":{"type":"array","minItems":1,"maxItems":64,"items":{"type":"object","properties":{"description":{"type":"string","description":"Short label (3-8 words)"},"prompt":{"type":"string","description":"Full self-contained task for the child agent"}},"required":["description","prompt"]}},"model":{"type":"string","description":"Optional model id (default: current model)"}},"required":["tasks"]}}""");
}

fn put(dst: u8[..200000]&, s: const u8[:]) {
    let room = OUT_CAP - dst.len;
    if room <= 0 { return; }
    dst.append(if s.len > room { s[..room] } else { s[..] });
}

// A child's stderr goes to a private log of its own, never into the pipe with its JSON result. Only the
// "> tool summary" lines are read from it, for the dashboard; nothing in it reaches the model.
var log_seq: i64 = 0;
fn open_log(home: const u8[:], out: u8[>..]&) -> bool {
    guard tv::active && home.len > 0 else { return false; }
    log_seq++;
    let path = str(home, "/lane-", sys::getpid(), "-", log_seq, ".log");
    ::delete_file(path);   // left behind by a crashed run with the same process id
    guard pq::native_write_private(path, "") == 0 else { return false; }
    out.append(path);
    return true;
}
fn drop_log(k: Child&) {
    guard k.log.len > 0;
    ::delete_file(k.log); k.log.clear();
}
// Adds "HH:MM:SS tool summary" to the child's recent calls (0x1f between them) and drops the oldest ones.
fn add_event(k: Child&, s: const u8[:]) {
    var all: u8[>..] = [];
    all.append(k.acts);
    if all.len > 0 { all.push(0x1f); }
    var d: u8[>..] = []; sys::local_date(d);
    if d.len >= 16 {   // no seconds in it, but they are the same in every time zone
        let sec = (::time() as i64) % 60;
        all.append(d[11..16]); all.append(str(if sec < 10 { ":0" } else { ":" }, sec, " "));
    }
    var n: i64 = min(s.len, EVENT_CAP);
    while n > 0 && n < s.len && (s[n] & 0xC0) == 0x80 { n--; }
    for c in s[..n] { all.push(if c < 32 || c == 127 { ' ' } else { c }); }
    var events: i64 = 1;
    for c in all { if c == 0x1f { events++; } }
    var from: i64 = 0;
    while events > MAX_EVENTS { while all[from] != 0x1f { from++; } from++; events--; }
    k.acts.clear(); k.acts.append(all[from..]);
}
// Picks up the tool calls the child logged since the last look. An unfinished last line waits for the next one.
fn watch(k: Child&) {
    guard k.log.len > 0;
    var text: u8[>..] = [];
    guard sys::read_prefix(k.log, LOG_CAP, text) > 0;
    var end: i64 = text.len;
    while end > 0 && text[end - 1] != '\n' { end--; }
    var seen: i64 = 0;
    each_split(text[..end], '\n') {
        if starts_with(it, "> ") { seen++; if seen > k.ntools { add_event(k, it[2..]); } }
    };
    k.ntools = max(k.ntools, seen);
}

fn kill_all(kids: Child[>..<]&) {
    // SIGTERM first so each child jgoose kills its own bash/MCP process groups, then SIGKILL.
    for &k in kids { if k.started && !k.done { sys::proc_term(k.h); } }
    for &k in kids {
        if !k.done && !k.started { k.done = true; }
        if !k.done {
            var junk: u8[>..] = [];
            var n = 0;
            while n < 10 && sys::proc_read(k.h, 50, junk) == 1 { n++; junk.clear(); }
            sys::proc_kill(k.h); sys::proc_close(k.h); k.done = true;
        }
        drop_log(k);
    }
}

// --budget covers the children too. The agent sets parent_spent before the call and adds `spent` to its usage after it.
var parent_spent: f64 = 0.0;   // cost of the run so far
var spent:        f64 = 0.0;   // cost of the children of calls the agent has not counted yet

// Runs the subagent tool: spawns `jgoose -p - --json --mode M [--yes] [--allow ..]` children (parallel), appends their results.
// The model wrote the task, so it is not typed after -p, where its @paths would be read as files without a question:
// it goes to the child's stdin, and a prompt read from there is never scanned.
fn exec(cfg: const jc::Config&, input: const u8[:], out: u8[>..]&) -> bool {
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, perr = json::parse(if input.len == 0 { "{}" } else { input[..] }, doc, dec);
    guard root else { out.append("invalid input: "); out.append(perr); return false; }
    let tasks = json::member(root, "tasks");
    var n: i64 = 0;
    guard tasks else { out.append("missing 'tasks'"); return false; }
    json::each(tasks) { t => n++; };
    if n < 1 || n > MAX_TASKS { out.append("'tasks' must be an array of 1-64 {description, prompt} objects"); return false; }
    let m0, hm = json::as_string(json::member(root, "model"));
    var model: u8[>..] = [];
    model.append(if hm && m0.len > 0 { m0 } else { cfg.model[..] });
    if find(model, "@") < 0 { model.push('@'); model.append(config::provider_label(cfg)); }
    guard model.len <= 140 else { out.append("model id too long"); return false; }
    // Children get exactly the parent's permissions: --yes, the session's "don't ask again" grants, and at launch the mode.
    var perm: u8[>..] = [];
    if cfg.auto_approve { perm.append(" --yes"); }
    var csv: u8[>..] = [];
    each_split(grants, ',') { if it.len > 0 && it != "subagent" && csv.len + it.len < 512 { if csv.len > 0 { csv.push(','); } csv.append(it); } };
    if csv.len > 0 { perm.append(" --allow "); mcprpc::shell_quote(perm, csv); }
    var exe: u8[>..] = [];
    if exe_override.len > 0 { exe.append(exe_override); } else { sys::self_exe(exe); }

    // Each child gets an equal share of what is left of the budget. A child cannot know its cost before its first
    // request, so a share only stops the requests after that one.
    var share = 0.0;
    if router::budget_usd > 0.0 {
        let left = router::budget_usd - parent_spent - spent;
        guard left > 0.0 else { out.append("budget reached: no subagent was started. Raise it with /budget <usd> or /budget off"); return false; }
        share = left / n;
        // --budget is passed with four decimals, and 0 would mean no limit: a share too small to pass starts nobody
        guard share >= 0.0001 else { out.append("budget reached: what is left is too little to share among the subagents, none was started. Raise it with /budget <usd> or /budget off"); return false; }
        perm.append(" --budget "); format_flt(perm, share, 4);
    }

    untrusted = false;
    var kids: Child[>..<] = [];
    var bad:  u8[>..]     = [];
    json::each(tasks) { t =>
        let d, hd = json::as_string(json::member(t, "description"));
        let p, hp = json::as_string(json::member(t, "prompt"));
        if !hp || p.len == 0 { bad.append("every task needs a 'prompt'"); }
        else {
            var k = Child { h: -1, started: false, done: false, timed_out: false, is_err: false, code: -1, t0: 0.0, t1: 0.0, cost: 0.0, ntools: 0, log: [], acts: [], desc: [], cmd: [], prompt: [], out: [] };
            let dd = if hd && d.len > 0 { d } else { p };
            lane_desc(k.desc, dd);
            var cmd: u8[>..] = [];
            cmd.append("exec "); mcprpc::shell_quote(cmd, exe);
            cmd.append(" -p - --json"); cmd.append(perm); cmd.append(" --model "); mcprpc::shell_quote(cmd, model);
            if cmd.len + p.len + INSTRUCTION.len > CMD_CAP { bad.append("task prompt too long (max ~60 KB)"); }
            else {
                k.prompt.append(p); k.prompt.append(INSTRUCTION);
                var log: u8[>..] = [];
                if open_log(cfg.home, log) {   // without a log, stderr stays on /dev/null
                    var redirect: u8[>..] = []; redirect.append(" 2>>"); mcprpc::shell_quote(redirect, log);
                    if cmd.len + redirect.len <= CMD_CAP { cmd.append(redirect); k.log.append(log); }
                    else { ::delete_file(log); }
                }
                k.cmd.append(cmd); kids.push(k);
            }
        }
    };
    if bad.len > 0 { kill_all(kids); out.append(bad); return false; }

    let total = kids.len;
    let par = max_parallel();
    var finished: i64 = 0;
    ui::info(str("⤷ running ", total, " subagent", if total == 1 { "" } else { "s" }, " (", model, ", ", min(par, total), " at once)"));
    var last_pub = -1.0;
    while finished < total {
        if ui::poll_cancel() {
            // what the children are known to have cost stays counted; one stopped mid-run counts as its share
            for k in kids {
                if k.h >= 0 {
                    var r: u8[>..] = [];
                    var c = -1.0;
                    if k.done { outcome(k.out, r, c); }
                    spent += if c < 0.0 { share } else { c };
                }
            }
            kill_all(kids);
            ui::lanes_set("");
            out.append("cancelled by user; all subagents killed");
            return false;
        }
        // start queued tasks up to the parallel limit
        var running: i64 = 0;
        for k in kids { if k.started && !k.done { running++; } }
        // children that finished have reported their cost: once that reaches the budget, none of the waiting ones starts
        var known = parent_spent + spent;
        for k in kids { if k.done { known += k.cost; } }
        let broke = router::budget_usd > 0.0 && known >= router::budget_usd;
        for &k in kids {
            if running < par && !k.started && !k.done {
                k.started = true; k.t0 = ::time();
                if broke { drop_log(k); k.done = true; k.is_err = true; k.t1 = k.t0; put(k.out, "not started: the budget was spent by the subagents before it"); finished++; continue; }
                // The mode can change while a task waits for its turn. Plan mode starts no subagents, as in agent::gate.
                let mode = tv::live_mode(cfg);
                if mode == jc::MODE_PLAN { drop_log(k); k.done = true; k.is_err = true; k.t1 = k.t0; put(k.out, "not started: plan mode was switched on"); finished++; continue; }
                k.h = sys::proc_open_keys(str(k.cmd, if mode == jc::MODE_AUTO_EDIT { " --mode auto-edit" } else { " --mode normal" }), cfg.cwd, 0);
                if k.h < 0 && running > 0 { k.started = false; running = par; }   // process table full: retry when one exits
                else if k.h < 0 { drop_log(k); k.done = true; k.is_err = true; k.t1 = k.t0; put(k.out, "failed to spawn child process"); finished++; }
                else {
                    running++;
                    // a child that does not take its task in must not go on with a part of it
                    if sys::proc_write_within(k.h, k.prompt, 10000) == -2 { sys::proc_kill(k.h); }
                    sys::proc_close_stdin(k.h);
                }
            }
        }
        let poll = (if running > 0 { max(2, 40 / running) } else { 20 }) as i32;
        for &k in kids {
            if k.started && !k.done {
                var chunk: u8[>..] = [];
                let rc = sys::proc_read(k.h, poll, chunk);
                put(k.out, chunk);
                let expired = ::time() - k.t0 > TIMEOUT_S;
                if rc != 1 || expired {
                    if rc == 1 { sys::proc_kill(k.h); k.timed_out = true; }
                    k.code = sys::proc_exit_code(k.h);
                    sys::proc_close(k.h);
                    k.done = true; k.t1 = ::time();
                    var res: u8[>..] = [];
                    var c = 0.0;
                    let hr = outcome(k.out, res, c);
                    k.is_err = !hr || k.timed_out;
                    // as in the final sum: one that reported no cost counts as its whole share
                    k.cost = if c < 0.0 { share } else { c };
                    watch(k); drop_log(k);
                    finished++;
                    ui::info(str("⤷ subagent ", finished, "/", total, " ", if k.is_err { "failed" } else { "done" }, ": ", k.desc));
                    last_pub = -1.0;
                }
            }
        }
        let now = ::time();
        if last_pub < 0.0 || now - last_pub >= 0.5 {
            last_pub = now;
            for &k in kids { if k.started && !k.done { watch(k); } }
            publish(kids);
        }
    }
    ui::lanes_set("");

    var any_ok = false;
    var total_cost = 0.0;
    var i = 0;
    for k in kids {
        i++;
        var res: u8[>..] = [];
        var cost = 0.0;
        let hr = outcome(k.out, res, cost);
        // a child that reported no cost: nobody knows what it spent, so all of its share counts. A reported 0 is 0.
        // (k.h: only a child that was really started; one skipped in plan mode or never spawned sent no request)
        if cost < 0.0 { cost = if k.h >= 0 { share } else { 0.0 }; }
        let is_err = k.is_err;
        if !is_err { any_ok = true; }
        total_cost += cost;
        out.append(str("## Subagent ", i, ": ", k.desc, "\n"));
        out.append(str("status: ", if is_err { "error" } else { "ok" }, "  cost: $"));
        format(out, cost);
        if k.timed_out { out.append("  (timed out after 10 min)"); }
        out.push('\n');
        if hr { out.append(res); }
        else {
            out.append(str("(no JSON result, exit code ", k.code, ")\n"));
            let raw = trim(k.out);
            out.append(if raw.len > 2000 { raw[raw.len - 2000..] } else { raw });
        }
        out.append("\n\n");
    }
    out.append("total cost: $"); format(out, total_cost);
    spent += total_cost;
    return any_ok;
}

// JGOOSE_MAX_PARALLEL, default 12, capped at MAX_PARALLEL (the native process table has 32 slots, shared with MCP servers).
var par_override: i64 = 0;   // test hook
fn max_parallel() -> i64 {
    if par_override > 0 { return par_override; }
    var v: u8[>..] = [];
    if ::env("JGOOSE_MAX_PARALLEL", v) {
        let n, ok = parse_int(trim(v));
        if ok && n >= 1 { return min(n, MAX_PARALLEL); }
    }
    return DEF_PARALLEL;
}

// One-line lane label: tabs/newlines become spaces.
fn lane_desc(dst: u8[..256]&, s: const u8[:]) {
    for c in (if s.len > 256 { s[..256] } else { s[..] }) { dst.push(if c == '\t' || c == '\n' || c == '\r' { ' ' } else { c }); }
}

// Parses a child's --json output (last line starting with '{'). Returns true when it reported a result without is_error.
// cost: what it reported, also 0; -1 when it reported none (killed, crashed), so nobody knows what it spent.
fn outcome(raw: const u8[:], res: u8[>..]&, cost: f64&) -> bool {
    var line: u8[>..] = [];
    each_split(raw, '\n') { l => let tl = trim(l); if tl.len > 0 && tl[0] == '{' { line.clear(); line.append(tl); } };
    var d2: json::Node[>..] = []; var dc2: u8[>..] = [];
    let r, pe = json::parse(if line.len > 0 { line[..] } else { "null" }, d2, dc2);
    let rs, hr = json::as_string(json::member(r, "result"));
    let ie, hie = json::as_bool(json::member(r, "is_error"));
    let c, hc = json::as_f64(json::member(r, "cost_usd"));
    cost = if hc { c } else { -1.0 };
    let ut, hu = json::as_bool(json::member(r, "untrusted"));
    if hu && ut { untrusted = true; }
    if hr { res.append(rs); }
    return hr && !(hie && ie);
}

// Publishes "state\tdesc\tseconds\tcost_usd\ttools\tevents\n" per task to the TUI dashboard (events: see add_event).
fn publish(kids: const Child[:]) {
    var t: u8[>..] = [];
    let now = ::time();
    for k in kids {
        t.append(if !k.started { "wait" } else if !k.done { "run" } else if k.is_err { "err" } else { "ok" });
        t.push('\t'); t.append(k.desc); t.push('\t');
        let secs = if !k.started { 0.0 } else if k.done { k.t1 - k.t0 } else { now - k.t0 };
        t.append(str(secs as i64)); t.push('\t'); format(t, k.cost);
        t.push('\t'); t.append(str(k.ntools)); t.push('\t'); t.append(k.acts); t.push('\n');
    }
    ui::lanes_set(t);
}
