// Context compaction (manual /compact and automatic in run_turn). OWNER: agent-tools lane.
namespace agent;
import std;
import src.types;
import src.provider;
import src.pricing;
import src.ui;

// Test hook: when > 0, used instead of pricing::context_window.
var window_override: i64 = 0;

fn ctext_msg(role: u8, text: const u8[:]) -> jc::Msg {
    var bs: jc::Block[>..] = [];
    bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: text });
    return jc::Msg { role: role, blocks: copy(bs) };
}

fn history_bytes(history: const jc::Msg[>..]&) -> i64 {
    var n: i64 = 0;
    for m in history { for b in m.blocks { n += b.text.len + b.name.len; } }
    return n;
}

// Percent of the context window in use (0 if the window is unknown).
// Uses the latest request's exact prompt size, or history bytes/4 before the first request.
fn context_percent(cfg: const jc::Config&, history: const jc::Msg[>..]&, usage: const jc::Usage&) -> i64 {
    let win = if window_override > 0 { window_override } else { pricing::context_window(cfg) };
    guard win > 0 else { return 0; }
    let used = if usage.last_input_tokens > 0 { usage.last_input_tokens } else { history_bytes(history) / 4 };
    return used * 100 / win;
}

fn append_block(tr: u8[>..]&, role: u8, b: const jc::Block&, cap: i64) {
    if b.kind == jc::TEXT { tr.append(if role == jc::USER { "USER: " } else { "ASSISTANT: " }); }
    else if b.kind == jc::TOOL_USE { tr.append(str("TOOL CALL ", b.name, ": ")); }
    else if b.kind == jc::TOOL_RESULT { tr.append(if b.is_error { "TOOL ERROR: " } else { "TOOL RESULT: " }); }
    else { return; }
    if b.text.len > cap { tr.append(b.text[0..cap]); tr.append(" ...(truncated)"); } else { tr.append(b.text); }
    tr.append("\n\n");
}

// Byte budget for the summary request's transcript: about half the context window (4 bytes/token).
fn transcript_budget(cfg: const jc::Config&) -> i64 {
    let win = if window_override > 0 { window_override } else { pricing::context_window(cfg) };
    let b = if win > 0 { win * 2 } else { 200000 };
    return if budget_cap > 0 && budget_cap < b { budget_cap } else { b };
}
// Upper limit in bytes for the summary request's transcript, 0 = none. Set while compacting after the provider said
// the context is full: the window jgoose assumed was then too large, or unknown.
var budget_cap: i64 = 0;

// True if a provider error says that the request did not fit the model's context window.
fn context_overflow(err: const u8[:]) -> bool {
    var low: u8[>..] = [];
    for c in err { low.push(if c >= 'A' && c <= 'Z' { c + 32 } else { c }); }
    for s in ["context length", "context_length", "context window", "context size", "context_size", "maximum context",
              "prompt is too long", "too many tokens", "input is too long", "exceeds the available context"] {
        if find(low, s) >= 0 { return true; }
    }
    return false;
}

// History must end in a user message for the turn to go on after a compaction.
fn resume_after_compact(history: jc::Msg[>..]&) {
    var last_user = false;
    for m in history { last_user = m.role == jc::USER; }
    if !last_user { history.push(ctext_msg(jc::USER, "Context was compacted automatically. Continue the current task from the summary above.")); }
    compact_len = history.len;
}

// The provider refused a request because the context is full. Summarizes the conversation so the request can be sent
// again. False if there is nothing to summarize or the summary failed (err then says why).
fn compact_overflow(cfg: const jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, err: u8[>..]&) -> bool {
    guard history.len > 2 else { return false; }
    ui::info("⟳ the model says its context is full, compacting…");
    budget_cap = max(history_bytes(history) / 2, 4000);   // half of what did not fit
    var cerr: u8[>..] = [];
    let ok = compact(cfg, history, usage, cerr);
    budget_cap = 0;
    guard ok else { err.append(str(" (compacting did not help: ", cerr, ")")); return false; }
    resume_after_compact(history);
    return true;
}

// Summarizes history into one user/assistant exchange. The most recent user turn is kept verbatim
// after the summary when it is small. Old tool outputs are capped and, if the transcript is still over
// budget, the oldest part is dropped so the summary request fits. False (err set) on failure; history untouched.
fn compact(cfg: const jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, err: u8[>..]&) -> bool {
    guard history.len > 0 else { err.append("nothing to compact"); return false; }
    let budget = transcript_budget(cfg);
    // Find the start of the last user turn (a user message with text) and the size of the tail from there.
    var last_turn: i64 = -1;
    var idx:       i64 = 0;
    for m in history {
        var has_text = false;
        for b in m.blocks { if b.kind == jc::TEXT { has_text = true; } }
        if m.role == jc::USER && has_text { last_turn = idx; }
        idx++;
    }
    var tail_bytes: i64 = 0;
    idx = 0;
    for m in history { if last_turn >= 0 && idx >= last_turn { for b in m.blocks { tail_bytes += b.text.len + b.name.len; } } idx++; }
    let keep_from = if last_turn > 0 && tail_bytes < budget / 4 { last_turn } else { history.len };

    var body: u8[>..] = [];
    idx = 0;
    for m in history {
        guard idx < keep_from; idx++;
        let cap = if keep_from - idx < 6 { 2000 } else { 500 };
        for b in m.blocks { append_block(body, m.role, b, cap); }
    }
    var tr: u8[>..] = [];
    tr.append("Summarize this conversation:\n\n");
    if body.len > budget {
        tr.append("...(earlier conversation omitted)\n\n");
        tr.append(body[body.len - budget..]);
    } else { tr.append(body); }
    var sys_p: u8[>..] = [];
    sys_p.append("You summarize a coding-agent conversation so it can continue with a much smaller context. ");
    sys_p.append("Write a dense summary covering: the user's goals and constraints, decisions made, files read or changed (with paths), commands run and their key results, errors encountered, and the exact current state and next steps. ");
    sys_p.append("Keep identifiers, paths and numbers exact. Output only the summary.");
    var tmp: jc::Msg[>..] = [];
    tmp.push(ctext_msg(jc::USER, tr));
    guard provider::complete(cfg, sys_p, "", tmp, usage, err) else { return false; }
    var summary: u8[>..] = [];
    idx = 0;
    for m in tmp { idx++; guard idx == tmp.len && m.role == jc::ASSISTANT; for b in m.blocks { if b.kind == jc::TEXT { summary.append(b.text); } } }
    guard summary.len > 0 else { err.append("empty summary"); return false; }
    var tail: jc::Msg[>..] = [];
    idx = 0;
    for m in history { if idx >= keep_from { tail.push(copy(m)); } idx++; }
    history.clear();
    history.push(ctext_msg(jc::USER, "Summary of the conversation so far (compacted). Continue from here."));
    history.push(ctext_msg(jc::ASSISTANT, summary));
    for m in tail { history.push(copy(m)); }
    usage.last_input_tokens = 0;   // unknown until the next request; history bytes/4 is used meanwhile
    return true;
}

// After a failed auto-compact, skip this many maybe_compact calls before trying again.
var compact_backoff: i64  = 0;
var compact_len:     i64  = 0;       // messages in history right after the last automatic compaction, 0 = none yet
var compact_stopped: bool = false;   // the user cancelled the last automatic compaction

// Called before each provider request in run_turn. Compacts when over 80% and leaves history ending in a
// user message so the turn can continue. Returns true if it compacted.
fn maybe_compact(cfg: const jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&) -> bool {
    let pct = context_percent(cfg, history, usage);
    guard pct > 80 && history.len > 2 else { return false; }
    if compact_backoff > 0 { compact_backoff--; return false; }
    ui::info(str("⟳ context ", pct, "% full, compacting…"));
    var err: u8[>..] = [];
    compact_stopped = false;
    guard compact(cfg, history, usage, err) else {
        if provider::stopped { compact_stopped = true; return false; }
        compact_backoff = 10;
        ui::error(str("auto-compact failed: ", err, " (will retry in 10 steps)"));
        return false;
    }
    resume_after_compact(history);
    return true;
}
