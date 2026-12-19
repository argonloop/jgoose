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

// Summarizes history into one user/assistant exchange. False (err set) on failure; history is untouched then.
fn compact(cfg: const jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, err: u8[>..]&) -> bool {
    guard history.len > 0 else { err.append("nothing to compact"); return false; }
    var tr: u8[>..] = [];
    tr.append("Summarize this conversation:\n\n");
    for m in history {
        for b in m.blocks {
            if b.kind == jc::TEXT { tr.append(if m.role == jc::USER { "USER: " } else { "ASSISTANT: " }); tr.append(b.text); }
            else if b.kind == jc::TOOL_USE { tr.append(str("TOOL CALL ", b.name, ": ", b.text)); }
            else if b.kind == jc::TOOL_RESULT {
                tr.append(if b.is_error { "TOOL ERROR: " } else { "TOOL RESULT: " });
                if b.text.len > 2000 { tr.append(b.text[0 .. 2000]); tr.append(" ...(truncated)"); } else { tr.append(b.text); }
            }
            else { continue; }
            tr.append("\n\n");
        }
    }
    var sys_p: u8[>..] = [];
    sys_p.append("You summarize a coding-agent conversation so it can continue with a much smaller context. ");
    sys_p.append("Write a dense summary covering: the user's goals and constraints, decisions made, files read or changed (with paths), commands run and their key results, errors encountered, and the exact current state and next steps. ");
    sys_p.append("Keep identifiers, paths and numbers exact. Output only the summary.");
    var tmp: jc::Msg[>..] = [];
    tmp.push(ctext_msg(jc::USER, tr));
    guard provider::complete(cfg, sys_p, "", tmp, usage, err) else { return false; }
    var summary: u8[>..] = [];
    var idx = 0;
    for m in tmp { idx++; guard idx == tmp.len && m.role == jc::ASSISTANT; for b in m.blocks { if b.kind == jc::TEXT { summary.append(b.text); } } }
    guard summary.len > 0 else { err.append("empty summary"); return false; }
    history.clear();
    history.push(ctext_msg(jc::USER, "Summary of the conversation so far (compacted). Continue from here."));
    history.push(ctext_msg(jc::ASSISTANT, summary));
    usage.last_input_tokens = 0;   // unknown until the next request; history bytes/4 is used meanwhile
    return true;
}

// Called before each provider request in run_turn. Compacts when over 80% and leaves history ending in a
// user message so the turn can continue. Returns true if it compacted.
fn maybe_compact(cfg: const jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&) -> bool {
    let pct = context_percent(cfg, history, usage);
    guard pct > 80 && history.len > 2 else { return false; }
    ui::info(str("⟳ context ", pct, "% full, compacting…"));
    var err: u8[>..] = [];
    guard compact(cfg, history, usage, err) else { ui::error(str("auto-compact failed: ", err)); return false; }
    history.push(ctext_msg(jc::USER, "Context was compacted automatically. Continue the current task from the summary above."));
    return true;
}
