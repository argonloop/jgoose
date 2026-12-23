// Offline unit tests for the models lane: router heuristic, budget, local provider config, /local listing.
import std;
import os;
import src.types;
import src.router;
import src.config;
import src.pricing;
import src.cmd_models;
import src.sys;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }

fn msg(role: u8, kind: u8, text: const u8[:], is_error: bool) -> jc::Msg {
    var bs: jc::Block[>..] = [];
    bs.push(jc::Block { kind: kind, is_error: is_error, id: "t1", name: "bash", text: text });
    return jc::Msg { role: role, blocks: copy(bs) };
}
fn pick(h: jc::Msg[>..]&, label: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    router::choose("strong-m", label, h, out);
    return out;
}

fn main() {
    // router: off -> no pick
    var h: jc::Msg[>..] = [];
    h.push(msg(jc::USER, jc::TEXT, "what is 2+2", false));
    router::on = false;
    check(pick(h, "openrouter").len == 0, "router off keeps model");
    router::on = true;
    check(pick(h, "openrouter") == "deepseek/deepseek-v4-flash", "short prompt -> cheap (openrouter default)");
    check(pick(h, "anthropic") == "claude-haiku-5-5", "anthropic cheap default");
    check(pick(h, "local").len == 0, "local has no cheap tier");
    // tool follow-up without error stays cheap
    h.push(msg(jc::ASSISTANT, jc::TOOL_USE, "{}", false));
    h.push(msg(jc::USER, jc::TOOL_RESULT, "ok", false));
    check(pick(h, "openrouter") == "deepseek/deepseek-v4-flash", "tool follow-up ok -> cheap");
    // tool error -> strong
    h.push(msg(jc::ASSISTANT, jc::TOOL_USE, "{}", false));
    h.push(msg(jc::USER, jc::TOOL_RESULT, "boom", true));
    check(pick(h, "openrouter") == "strong-m", "after tool error -> strong");
    // new turn resets the error
    h.push(msg(jc::ASSISTANT, jc::TEXT, "sorry", false));
    h.push(msg(jc::USER, jc::TEXT, "thanks", false));
    check(pick(h, "openrouter") == "deepseek/deepseek-v4-flash", "new turn resets tool error");
    // keywords
    var k: jc::Msg[>..] = [];
    k.push(msg(jc::USER, jc::TEXT, "Please Refactor this", false));
    check(pick(k, "openrouter") == "strong-m", "refactor keyword -> strong");
    var d: jc::Msg[>..] = [];
    d.push(msg(jc::USER, jc::TEXT, "help me DEBUG the crash", false));
    check(pick(d, "openrouter") == "strong-m", "debug keyword -> strong");
    // long prompt
    var lp: u8[>..]      = []; var i = 0; while i < 500 { lp.push('x'); i++; }
    var l:  jc::Msg[>..] = []; l.push(msg(jc::USER, jc::TEXT, lp, false));
    check(pick(l, "openrouter") == "strong-m", "long prompt -> strong");
    // long context
    var big: u8[>..]      = []; i = 0; while i < 30000 { big.push('y'); i++; }
    var c:   jc::Msg[>..] = [];
    c.push(msg(jc::USER, jc::TEXT, "earlier", false));
    c.push(msg(jc::ASSISTANT, jc::TEXT, big, false));
    c.push(msg(jc::USER, jc::TEXT, "short", false));
    check(pick(c, "openrouter") == "strong-m", "long context -> strong");
    // overrides
    router::cheap.append("my-cheap"); router::strong.append("my-strong");
    check(pick(h, "openrouter") == "my-cheap", "router_cheap override");
    check(pick(k, "openrouter") == "my-strong", "router_strong override");
    router::cheap.clear(); router::strong.clear(); router::on = false;

    // budget
    var m: u8[>..] = [];
    router::budget_usd = 0.0;
    check(router::budget_ok(100.0, m), "no cap: always ok");
    router::budget_usd = 1.0;
    check(router::budget_ok(0.5, m), "under cap ok");
    check(!router::budget_ok(1.0, m) && find(m, "budget reached") >= 0, "at cap refused");
    var st: u8[>..] = []; router::budget_status(0.25, st);
    check(find(st, "0.7500 left") >= 0, str("status shows remaining: ", st));
    router::budget_usd = 0.0;

    // config: local provider, flags, env
    var cfg = config::new_config(); var args = config::new_args(); var err: u8[>..] = [];
    sys::setenv("JGOOSE_BASE_URL", ""); sys::setenv("JGOOSE_MODEL", "");
    let av0 = ["jgoose", "--provider", "local", "--budget", "2.5"];
    check(config::load_from(cfg, args, av0, err), str("load local: ", err));
    check(cfg.base_url == "http://localhost:11434/v1" && cfg.api_key.len == 0, str("local defaults, no key: ", cfg.base_url, " key=", cfg.api_key.len));
    check(config::provider_label(cfg) == "local", "label local");
    check(router::budget_usd == 2.5, "--budget sets cap");
    check(pricing::cost(cfg, 1000000, 1000000) == 0.0, "local cost 0");
    // a local model is not in the OpenRouter list: nothing is downloaded for it and no cache file appears
    var lhome: u8[>..] = []; ::env("TMPDIR", lhome); if lhome.len == 0 { lhome.append("/tmp"); }
    lhome.append(str("/jgoose-local-", ::time() as i64)); ::make_dir(lhome);
    cfg.home.clear(); cfg.home.append(lhome);
    var ltext: u8[>..] = [];
    pricing::fetch_failed = false;
    check(!pricing::load_cache(cfg, ltext) && ltext.len == 0, "local model: no model list is loaded");
    check(!pricing::fetch_failed, "local model: no download was tried");
    check(!::read_file(str(lhome, "/models_cache.json"), ltext), "local model: no cache file is written");
    check(pricing::context_window(cfg) == 0, "local model: window unknown without the setting");
    var cfg2 = config::new_config(); var args2 = config::new_args(); err.clear();
    sys::setenv("JGOOSE_BUDGET", "0.75"); sys::setenv("JGOOSE_ROUTER", "1");
    let av1 = ["jgoose", "--provider", "ollama"];
    check(config::load_from(cfg2, args2, av1, err), "load ollama alias");
    check(router::budget_usd == 0.75 && router::on, "JGOOSE_BUDGET + JGOOSE_ROUTER");
    var cfg3 = config::new_config(); var args3 = config::new_args(); err.clear();
    let av2 = ["jgoose", "--budget", "abc"];
    check(!config::load_from(cfg3, args3, av2, err), "bad --budget rejected");
    sys::setenv("JGOOSE_BUDGET", ""); sys::setenv("JGOOSE_ROUTER", "");

    // /local listing against an unreachable port fails cleanly
    var ids: u8[>..] = [];
    check(!cmdmd::local_models("http://127.0.0.1:1/v1", ids), "no server -> false");

    print(fails, " failed");
    if fails > 0 { exit(1); }
}
