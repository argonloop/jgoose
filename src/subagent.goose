// Subagents: parallel child jgoose processes. OWNER: mcp-subagents lane. Keep signatures stable.
namespace subagent;
import std;
import os;
import json;
import src.types;
import src.sys;
import src.ui;
import src.config;
import src.mcp_rpc;

let MAX_TASKS:   i64         = 6;
let TIMEOUT_S:   f64         = 600.0;
let OUT_CAP:     i64         = 200000;
let INSTRUCTION: const u8[:] = "\n\nYou are a subagent running non-interactively. Work autonomously to complete the task without asking questions. End with a concise report of what you did and found.";

// Comma-separated tools the user allowed for this session (kept in sync by agent::allow); children inherit them.
var grants: u8[>..] = [];

// Test hook: when non-empty, used instead of self_exe.
var exe_override: u8[>..] = [];

struct Child { h: i32, done: bool, timed_out: bool, code: i32, desc: u8[..256], out: u8[..200000] }

// Appends ",{tool}" for the "subagent" tool (Anthropic tool shape).
fn schema_json(out: u8[>..]&) {
    out.append(",{\"name\":\"subagent\",\"description\":");
    json::format_string(out, "Run 1-6 independent tasks in parallel, each in its own autonomous child agent (same working directory and the same permission mode as you; actions that would need user approval are refused in the child). Each child gets only its prompt, so make prompts self-contained. Returns each task's final report, error status and cost.");
    out.append(""","input_schema":{"type":"object","properties":{"tasks":{"type":"array","minItems":1,"maxItems":6,"items":{"type":"object","properties":{"description":{"type":"string","description":"Short label (3-8 words)"},"prompt":{"type":"string","description":"Full self-contained task for the child agent"}},"required":["description","prompt"]}},"model":{"type":"string","description":"Optional model id (default: current model)"}},"required":["tasks"]}}""");
}

fn put(dst: u8[..200000]&, s: const u8[:]) {
    let room = OUT_CAP - dst.len;
    if room <= 0 { return; }
    dst.append(if s.len > room { s[..room] } else { s[..] });
}

fn kill_all(kids: Child[>..<]&) {
    // SIGTERM first so each child jgoose kills its own bash/MCP process groups, then SIGKILL.
    for &k in kids { if !k.done { sys::proc_term(k.h); } }
    for &k in kids {
        if !k.done {
            var junk: u8[>..] = [];
            var n = 0;
            while n < 10 && sys::proc_read(k.h, 50, junk) == 1 { n++; junk.clear(); }
            sys::proc_kill(k.h); sys::proc_close(k.h); k.done = true;
        }
    }
}

// Runs the subagent tool: spawns `jgoose -p <task> --json --mode M [--yes] [--allow ..]` children (parallel), appends their results.
fn exec(cfg: const jc::Config&, input: const u8[:], out: u8[>..]&) -> bool {
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, perr = json::parse(if input.len == 0 { "{}" } else { input[..] }, doc, dec);
    guard root else { out.append("invalid input: "); out.append(perr); return false; }
    let tasks = json::member(root, "tasks");
    var n: i64 = 0;
    guard tasks else { out.append("missing 'tasks'"); return false; }
    json::each(tasks) { t => n++; };
    if n < 1 || n > MAX_TASKS { out.append("'tasks' must be an array of 1-6 {description, prompt} objects"); return false; }
    let m0, hm = json::as_string(json::member(root, "model"));
    var model: u8[>..] = [];
    model.append(if hm && m0.len > 0 { m0 } else { cfg.model[..] });
    if find(model, "@") < 0 { model.push('@'); model.append(config::provider_label(cfg)); }
    guard model.len <= 140 else { out.append("model id too long"); return false; }
    // Children get exactly the parent's permissions: mode, --yes, and the session's "don't ask again" grants.
    var perm: u8[>..] = [];
    perm.append(if cfg.mode == jc::MODE_PLAN { " --mode plan" } else if cfg.mode == jc::MODE_AUTO_EDIT { " --mode auto-edit" } else { " --mode normal" });
    if cfg.auto_approve { perm.append(" --yes"); }
    var csv: u8[>..] = [];
    each_split(grants, ',') { if it.len > 0 && it != "subagent" { if csv.len > 0 { csv.push(','); } csv.append(it); } };
    if csv.len > 0 && csv.len <= 512 { perm.append(" --allow "); mcprpc::shell_quote(perm, csv); }
    var exe: u8[>..] = [];
    if exe_override.len > 0 { exe.append(exe_override); } else { sys::self_exe(exe); }

    var kids: Child[>..<] = [];
    var bad:  u8[>..]     = [];
    json::each(tasks) { t =>
        let d, hd = json::as_string(json::member(t, "description"));
        let p, hp = json::as_string(json::member(t, "prompt"));
        if !hp || p.len == 0 { bad.append("every task needs a 'prompt'"); }
        else {
            var k = Child { h: -1, done: false, timed_out: false, code: -1, desc: [], out: [] };
            let dd = if hd && d.len > 0 { d } else { p };
            k.desc.append(if dd.len > 256 { dd[..256] } else { dd[..] });
            var cmd: u8[>..] = [];
            mcprpc::shell_quote(cmd, exe);
            cmd.append(" -p "); mcprpc::shell_quote(cmd, str(p, INSTRUCTION));
            cmd.append(" --json"); cmd.append(perm); cmd.append(" --model "); mcprpc::shell_quote(cmd, model);
            cmd.append(" </dev/null");
            k.h = sys::proc_open(cmd, cfg.cwd, 0);
            if k.h < 0 { k.done = true; put(k.out, "failed to spawn child process"); }
            kids.push(k);
        }
    };
    if bad.len > 0 { kill_all(kids); out.append(bad); return false; }

    let total = kids.len;
    var finished: i64 = 0;
    for k in kids { if k.done { finished++; } }
    ui::info(str("⤷ running ", total, " subagent", if total == 1 { "" } else { "s" }, " (", model, ")"));
    let t0 = ::time();
    while finished < total {
        if ui::poll_cancel() {
            kill_all(kids);
            out.append("cancelled by user; all subagents killed");
            return false;
        }
        let expired = ::time() - t0 > TIMEOUT_S;
        for &k in kids {
            if !k.done {
                var chunk: u8[>..] = [];
                let rc = sys::proc_read(k.h, 20, chunk);
                put(k.out, chunk);
                if rc != 1 || expired {
                    if rc == 1 { sys::proc_kill(k.h); k.timed_out = true; }
                    k.code = sys::proc_exit_code(k.h);
                    sys::proc_close(k.h);
                    k.done = true;
                    finished++;
                    ui::info(str("⤷ subagent ", finished, "/", total, " done: ", k.desc));
                }
            }
        }
    }

    var any_ok = false;
    var total_cost = 0.0;
    var i = 0;
    for k in kids {
        i++;
        // the JSON object is the last line starting with '{'
        var line: u8[>..] = [];
        each_split(k.out, '\n') { l => let tl = trim(l); if tl.len > 0 && tl[0] == '{' { line.clear(); line.append(tl); } };
        var d2: json::Node[>..] = []; var dc2: u8[>..] = [];
        let r, pe = json::parse(if line.len > 0 { line[..] } else { "null" }, d2, dc2);
        let res, hr = json::as_string(json::member(r, "result"));
        let ie, hie = json::as_bool(json::member(r, "is_error"));
        var cost, hc = json::as_f64(json::member(r, "cost_usd"));
        if !hc { cost = 0.0; }
        let is_err = k.timed_out || !hr || (hie && ie);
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
    return any_ok;
}
