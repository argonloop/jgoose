// Live test for provider::complete. Usage: provider_test <openai|openrouter|anthropic>
import std;
import os;
import src.types;
import src.provider;

let TOOLS = "[{\"name\":\"get_weather\",\"description\":\"Get the weather for a city\",\"input_schema\":{\"type\":\"object\",\"properties\":{\"city\":{\"type\":\"string\"}},\"required\":[\"city\"]}}]";

fn msg(role: u8, kind: u8, id: const u8[:], text: const u8[:], is_error: bool) -> jc::Msg {
    var bs: jc::Block[>..] = [];
    bs.push(jc::Block { kind: kind, is_error: is_error, id: id, name: "", text: text });
    return jc::Msg { role: role, blocks: copy(bs) };
}

fn main() {
    var which: u8[>..] = [];
    if arg_count() > 1 { arg(1, which); } else { which.append("openai"); }
    var key: u8[>..] = [];
    var cfg = jc::Config { provider: "openai", model: "gpt-5.4-mini", api_key: "", base_url: "", max_tokens: 512,
        cwd: "", home: "", session_id: "", auto_approve: false, mode: 0, verbose: true };
    if which == "openrouter" {
        cfg.base_url.append("https://openrouter.ai/api/v1");
        cfg.model.clear(); cfg.model.append("openai/gpt-4o-mini");
        env("OPENROUTER_API_KEY", key); cfg.api_key.append(key);
    } else if which == "anthropic" {
        cfg.provider.clear(); cfg.provider.append("anthropic");
        cfg.model.clear(); cfg.model.append("claude-3-5-haiku-latest");
        env("ANTHROPIC_API_KEY", key); cfg.api_key.append(key);
    } else if which == "anthropic-openrouter" {
        // Anthropic Messages API path, served by OpenRouter's Anthropic-compatible endpoint.
        cfg.provider.clear(); cfg.provider.append("anthropic");
        cfg.base_url.append("https://openrouter.ai/api");
        cfg.model.clear(); cfg.model.append("anthropic/claude-haiku-4.5");
        env("OPENROUTER_API_KEY", key); cfg.api_key.append(key);
    } else if which == "badkey" {
        cfg.api_key.append("sk-bad");
    } else {
        env("OPENAI_API_KEY", key); cfg.api_key.append(key);
    }
    var history: jc::Msg[>..] = [];
    history.push(msg(jc::USER, jc::TEXT, "", "What is the weather in Vilnius? Use the get_weather tool.", false));
    var usage = jc::Usage { input_tokens: 0, output_tokens: 0 };
    var err: u8[>..] = [];
    guard provider::complete(cfg, "You are a test assistant.", TOOLS, history, usage, err) else { print("FAIL1: ", err); exit(1); }
    var call_id: u8[>..] = [];
    for m in history { for b in m.blocks { if b.kind == jc::TOOL_USE { print("\ntool_use id=", b.id, " name=", b.name, " input=", b.text); call_id.clear(); call_id.append(b.id); } } }
    guard call_id.len > 0 else { print("FAIL: no tool call"); exit(1); }
    history.push(msg(jc::USER, jc::TOOL_RESULT, call_id, "Vilnius: -3C, light snow", false));
    guard provider::complete(cfg, "You are a test assistant.", TOOLS, history, usage, err) else { print("FAIL2: ", err); exit(1); }
    print("\nmessages=", history.len, " usage in=", usage.input_tokens, " out=", usage.output_tokens);
    print("PASS");
}
