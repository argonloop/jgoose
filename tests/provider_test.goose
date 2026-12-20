// Live test for provider::complete. Usage: provider_test <openai|openrouter|anthropic>
// live-test (calls real provider APIs; needs API keys)
import std;
import os;
import src.types;
import src.provider;
import src.pricing;

let TOOLS = "[{\"name\":\"get_weather\",\"description\":\"Get the weather for a city\",\"input_schema\":{\"type\":\"object\",\"properties\":{\"city\":{\"type\":\"string\"}},\"required\":[\"city\"]}}]";

fn msg(role: u8, kind: u8, id: const u8[:], text: const u8[:], is_error: bool) -> jc::Msg {
    var bs: jc::Block[>..] = [];
    bs.push(jc::Block { kind: kind, is_error: is_error, id: id, name: "", text: text });
    return jc::Msg { role: role, blocks: copy(bs) };
}

// 16x16 solid red PNG.
let RED_PNG = "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAF0lEQVR4nGP4z8BAEiJN9aiGUQ1DSgMAkPn/Afnh+ngAAAAASUVORK5CYII=";

fn last_text(history: jc::Msg[>..]&, out: u8[>..]&) {
    out.clear();
    for m in history { if m.role == jc::ASSISTANT { out.clear(); for b in m.blocks { if b.kind == jc::TEXT { out.append(b.text); } } } }
}

fn extra(which: const u8[:]) {
    var key: u8[>..] = [];
    env("OPENROUTER_API_KEY", key);
    var cfg = jc::Config { provider: "openai", model: "openai/gpt-5.4-mini", api_key: "", base_url: "https://openrouter.ai/api/v1", max_tokens: 256,
        cwd: "", home: "/tmp/jgoose-provider-test", session_id: "", auto_approve: false, mode: 0, verbose: false };
    cfg.api_key.append(key);
    var history: jc::Msg[>..] = [];
    var usage = jc::Usage { input_tokens: 0, output_tokens: 0 };
    var err: u8[>..] = [];
    var out: u8[>..] = [];
    if which == "cost" {
        history.push(msg(jc::USER, jc::TEXT, "", "Say hi in one word.", false));
        guard provider::complete(cfg, "", "[]", history, usage, err) else { print("FAIL: ", err); exit(1); }
        print("\nlast_input=", usage.last_input_tokens, " cost_usd=", usage.cost_usd, " ctx=", pricing::context_window(cfg));
        guard usage.cost_usd > 0.0 && usage.last_input_tokens > 0 && pricing::context_window(cfg) > 0 else { print("FAIL: no cost/usage"); exit(1); }
        // catalog price for a direct-anthropic id
        var a = copy(cfg); a.provider.clear(); a.provider.append("anthropic"); a.model.clear(); a.model.append("claude-sonnet-4-5");
        print("anthropic claude-sonnet-4-5 ctx=", pricing::context_window(a), " cost(1M in)=", pricing::cost(a, 1000000, 0));
        guard pricing::context_window(a) > 0 else { print("FAIL: anthropic id mapping"); exit(1); }
    } else if which == "image" || which == "image-anthropic" {
        if which == "image-anthropic" {
            cfg.provider.clear(); cfg.provider.append("anthropic");
            cfg.base_url.clear(); cfg.base_url.append("https://openrouter.ai/api");
            cfg.model.clear(); cfg.model.append("anthropic/claude-haiku-4.5");
        }
        var bs: jc::Block[>..] = [];
        bs.push(jc::Block { kind: jc::IMAGE, is_error: false, id: "red.png", name: "image/png", text: RED_PNG });
        bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: "What single color fills this image? Answer with one lowercase word." });
        history.push(jc::Msg { role: jc::USER, blocks: copy(bs) });
        guard provider::complete(cfg, "", "[]", history, usage, err) else { print("FAIL: ", err); exit(1); }
        last_text(history, out);
        print("\nanswer=", out);
        guard find(out[..], "red") >= 0 else { print("FAIL: not red"); exit(1); }
    } else {
        cfg.base_url.clear(); cfg.base_url.append("http://127.0.0.1:9/v1");
        cfg.fallback_model.append("openai/gpt-5.4-mini@openrouter");
        history.push(msg(jc::USER, jc::TEXT, "", "Say ok.", false));
        guard provider::complete(cfg, "", "[]", history, usage, err) else { print("FAIL: ", err); exit(1); }
        last_text(history, out);
        print("\nanswer=", out);
        guard out.len > 0 else { print("FAIL: empty"); exit(1); }
    }
    print("PASS");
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
    if which == "cost" || which == "image" || which == "fallback" || which == "image-anthropic" { extra(which); return; }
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
