// How hard the model thinks: /effort, or "effort" in config.json. Unset: nothing is sent and the model decides.
namespace effort;
import std;
import json;
import src.types;

let LEVELS = ["low", "medium", "high"];
var at: i64 = -1;   // index in LEVELS, -1 = the model's default

fn level() -> const u8[:] { return if at >= 0 { LEVELS[at] } else { "" }; }
// False for an unknown level. "off" goes back to the model's default.
fn set(s: const u8[:]) -> bool {
    if s == "off" || s == "default" { at = -1; return true; }
    for i in 0..LEVELS.len { if LEVELS[i] == s { at = i; return true; } }
    return false;
}

// Request members for the chat/completions APIs. Other servers may reject unknown members, so they get none.
fn openai(cfg: const jc::Config&, out: u8[>..]&) {
    guard at >= 0 else { return; }
    if find(cfg.base_url, "openrouter.ai") >= 0 { out.append(",\"reasoning\":{\"effort\":"); json::format_string(out, level()); out.push('}'); }
    else if cfg.base_url.len == 0 || find(cfg.base_url, "api.openai.com") >= 0 { out.append(",\"reasoning_effort\":"); json::format_string(out, level()); }
}
// Request members for the Anthropic Messages API. "summarized": without it the thinking text can come back empty.
fn anthropic(cfg: const jc::Config&, out: u8[>..]&) {
    guard at >= 0 && cfg.provider == "anthropic" else { return; }
    out.append(",\"thinking\":{\"type\":\"adaptive\",\"display\":\"summarized\"},\"output_config\":{\"effort\":");
    json::format_string(out, level()); out.push('}');
}
