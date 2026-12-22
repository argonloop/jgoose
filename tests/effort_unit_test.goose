// /effort: the level, the request members per provider, and the config file.
import std;
import os;
import json;
import src.types;
import src.config;
import src.effort;
import src.provider;
import src.cmd_models;

var fails = 0;
fn check(ok: bool, name: const u8[:]) { if ok { print("ok   ", name); } else { print("FAIL ", name); fails++; } }
fn mk(provider: const u8[:], url: const u8[:], home: const u8[:]) -> jc::Config {
    var c = jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 0, cwd: [], home: [], session_id: [], auto_approve: false, mode: 0, verbose: false };
    c.provider.append(provider); c.model.append("m1"); c.base_url.append(url); c.home.append(home);
    return c;
}
fn body(provider: const u8[:], url: const u8[:], out: u8[>..]&) {
    let c = mk(provider, url, "");
    var h: jc::Msg[>..] = []; var e: u8[>..] = [];
    out.clear();
    if provider == "anthropic" || provider == "claude" { provider::anthropic_body(c, "", "[]", h, out); } else { provider::openai_body(c, "", "[]", h, out, e); }
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(out, doc, dec);
    check(root != null, str("valid JSON for ", provider, " ", url));
}

fn main() {
    var b: u8[>..] = [];
    body("openai", "https://openrouter.ai/api/v1", b); check(find(b, "reasoning") < 0, "nothing is sent by default");
    check(!effort::set("huge") && effort::at < 0, "an unknown level is refused");
    check(effort::set("high"), "high is a level");
    body("openai", "https://openrouter.ai/api/v1", b); check(find(b, "\"reasoning\":{\"effort\":\"high\"}") >= 0, "OpenRouter");
    body("openai", "https://api.openai.com/v1", b); check(find(b, "\"reasoning_effort\":\"high\"") >= 0, "OpenAI");
    body("openai", "http://localhost:11434/v1", b); check(find(b, "reasoning") < 0, "a local server gets nothing");
    body("anthropic", "", b); check(find(b, "thinking") < 0 && find(b, "effort") < 0, "the Anthropic API gets nothing");
    let router = mk("openai", "https://openrouter.ai/api/v1", ""); let oai = mk("openai", "", "");
    let anth = mk("anthropic", "", ""); let cli = mk("claude", "", ""); let local = mk("openai", "http://localhost:11434/v1", "");
    check(effort::sent_to(router) && effort::sent_to(oai), "sent_to: OpenRouter and OpenAI");
    check(!effort::sent_to(anth) && !effort::sent_to(cli) && !effort::sent_to(local), "sent_to: not the Claude providers or a local server");
    body("claude", "", b); check(find(b, "output_config") < 0, "the Claude CLI prompt is unchanged");
    var hlp: u8[>..] = [];
    check(cmdmd::help("effort", hlp) && find(hlp, "Only OpenRouter and OpenAI get it") >= 0, "/help effort names the providers that get it");

    var home: u8[>..] = [];
    guard ::env("JGOOSE_HOME", home) && home.len > 0 else { print("FAIL JGOOSE_HOME is not set"); exit(1); }
    let path = str(home, "/config.json");
    ::write_file(path, "{\"model\":\"m1\",\"budget\":2,\"tui\":\"swarm\"}");
    let c = mk("openai", "", home);
    var t: u8[>..] = [];
    check(config::save_effort(c) && ::read_file(path, t) && find(t, "\"effort\":\"high\"") >= 0 && find(t, "\"budget\":2") >= 0 && find(t, "\"tui\":\"swarm\"") >= 0, str("saved next to the other keys: ", t));
    effort::set("off"); t.clear();
    check(config::save_effort(c) && ::read_file(path, t) && find(t, "effort") < 0 && find(t, "\"budget\":2") >= 0, str("off removes the key: ", t));
    if fails > 0 { exit(1); }
}
