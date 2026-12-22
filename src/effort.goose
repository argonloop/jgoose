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

fn openrouter(cfg: const jc::Config&) -> bool { return find(cfg.base_url, "openrouter.ai") >= 0; }
// Only OpenRouter and OpenAI get the level. Other servers may reject unknown members. The Anthropic API is left out on
// purpose: some of its models refuse the setting, and with thinking on it wants the thinking blocks back after a tool
// call, which jgoose does not keep.
fn sent_to(cfg: const jc::Config&) -> bool {
    guard cfg.provider != "anthropic" && cfg.provider != "claude" else { return false; }
    return openrouter(cfg) || cfg.base_url.len == 0 || find(cfg.base_url, "api.openai.com") >= 0;
}
// Request members for the chat/completions APIs.
fn openai(cfg: const jc::Config&, out: u8[>..]&) {
    guard at >= 0 && sent_to(cfg) else { return; }
    if openrouter(cfg) { out.append(",\"reasoning\":{\"effort\":"); json::format_string(out, level()); out.push('}'); }
    else { out.append(",\"reasoning_effort\":"); json::format_string(out, level()); }
}
