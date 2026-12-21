// Spend cap (O8 budget) and cheap/strong model router (O8 router). OWNER: models lane.
// Session state lives here (jc::Config is shared and fixed); config::load fills it from flags/env/config.json.
namespace router;
import std;
import src.types;

var budget_usd: f64     = 0.0;    // <= 0: no cap
var on:         bool    = false;  // router enabled
var cheap:      u8[>..] = [];     // router_cheap override ("" = per-provider default)
var strong:     u8[>..] = [];     // router_strong override ("" = the configured model)
var last_shown: u8[>..] = [];     // model last announced via ui::info

// Context size (sum of block text bytes) above which every request goes to the strong model.
let LONG_CONTEXT: i64 = 24000;
// Turn prompts longer than this are not "short".
let SHORT_PROMPT: i64 = 400;

// Budget check before a request. Returns false + msg when spent >= cap.
fn budget_ok(spent: f64, msg: u8[>..]&) -> bool {
    guard budget_usd > 0.0 && spent >= budget_usd else { return true; }
    msg.append("budget reached: spent $"); format_flt(msg, spent, 4);
    msg.append(" of $"); format_flt(msg, budget_usd, 2);
    msg.append(", no request sent. Raise it with /budget <usd> or /budget off");
    return false;
}

// "$x.xx of $y.yy ($z.zz left)" or "off".
fn budget_status(spent: f64, out: u8[>..]&) {
    if budget_usd <= 0.0 { out.append("off"); return; }
    var left = budget_usd - spent;
    if left < 0.0 { left = 0.0; }
    out.append("$"); format_flt(out, spent, 4); out.append(" of $"); format_flt(out, budget_usd, 2);
    out.append(" ($"); format_flt(out, left, 4); out.append(" left)");
}

// Default cheap model for a provider label (anthropic | openai | openrouter | local); "" = no cheap tier.
fn default_cheap(label: const u8[:]) -> const u8[:] {
    if label == "claude" { return "haiku"; }
    if label == "anthropic" { return "claude-haiku-5-5"; }
    if label == "openai" { return "gpt-5.4-nano"; }
    if label == "openrouter" { return "deepseek/deepseek-v4-flash"; }
    return "";
}

fn lower(c: u8) -> u8 { return if c >= 'A' && c <= 'Z' { c + 32 } else { c }; }
fn has_word_ci(s: const u8[:], w: const u8[:]) -> bool {
    guard s.len >= w.len else { return false; }
    var i: i64 = 0;
    while i + w.len <= s.len {
        var m = true;
        var j: i64 = 0;
        while j < w.len { if lower(s[i + j]) != w[j] { m = false; break; } j++; }
        if m { return true; }
        i++;
    }
    return false;
}

// True when this request should use the strong model. Deterministic, looks only at history:
//  - the turn's prompt (last user message with text) is long or mentions plan/design/debug/refactor/architect
//  - any tool result in the current turn was an error
//  - the context is long
// Otherwise cheap (a short prompt and its tool follow-ups without errors).
fn wants_strong(history: jc::Msg[>..]&) -> bool {
    var prompt: u8[>..] = [];
    var ctx:    i64     = 0;
    var tool_err = false;
    for m in history {
        var text: u8[>..] = [];
        var is_prompt = false;
        for b in m.blocks {
            ctx += b.text.len;
            if m.role == jc::USER && b.kind == jc::TEXT { text.append(b.text); is_prompt = true; }
            if b.kind == jc::TOOL_RESULT && b.is_error { tool_err = true; }
        }
        if is_prompt { prompt.clear(); prompt.append(text); tool_err = false; }   // new turn: reset
    }
    if tool_err || ctx > LONG_CONTEXT || prompt.len > SHORT_PROMPT { return true; }
    for w in ["plan", "design", "debug", "refactor", "architect"] { if has_word_ci(prompt, w) { return true; } }
    return false;
}

// Model to use for this request ("" = keep cfg.model). label = config::provider_label(cfg).
fn choose(model: const u8[:], label: const u8[:], history: jc::Msg[>..]&, out: u8[>..]&) {
    guard on else { return; }
    var c: u8[>..] = []; c.append(if cheap.len > 0 { cheap[..] } else { default_cheap(label) });
    var s: u8[>..] = []; s.append(if strong.len > 0 { strong[..] } else { model });
    guard c.len > 0 else { return; }
    out.append(if wants_strong(history) { s[..] } else { c[..] });
}
