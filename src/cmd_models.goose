// Slash commands of the models lane (O8, O9): /budget, /router, /local. OWNER: that lane only.
// run() returns a commands action code: 0 NONE (handled, output shown via ui::), 2 SEND (send `prompt`
// as a user message), 4 RELOAD_VIEW (history replaced). help() appends "/help <name>" text, false if unknown.
namespace cmdmd;
import std;
import json;
import src.types;
import src.ui;
import src.sys;
import src.config;
import src.router;
import src.effort;

fn run(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, cmd: const u8[:], arg: const u8[:], prompt: u8[>..]&) -> i32 {
    let a = trim(arg);
    if cmd == "effort" {
        var saved = false;
        if a.len > 0 {
            guard effort::set(a) else { ui::error("usage: /effort low | medium | high | off"); return 0; }
            saved = config::save_effort(cfg);
        }
        ui::info(str("effort: ", if effort::at >= 0 { effort::level() } else { "model default" }, if saved { " (saved)" } else { "" }, if effort::at >= 0 && !effort::sent_to(cfg) { ", but not used by the current provider: only OpenRouter and OpenAI get it" } else { "" }));
        return 0;
    }
    if cmd == "budget" {
        if a == "off" || a == "none" || a == "0" { router::budget_usd = 0.0; ui::info("budget: off"); return 0; }
        if a.len > 0 && a != "status" {
            var v_s = a;
            if v_s[0] == '$' { v_s = v_s[1..]; }
            let v, ok = ::parse_flt(v_s);
            guard ok && v > 0.0 else { ui::error("usage: /budget <usd> | off | status"); return 0; }
            router::budget_usd = v;
        }
        var s: u8[>..] = []; router::budget_status(usage.cost_usd, s);
        ui::info(str("budget: ", s));
        return 0;
    }
    if cmd == "router" {
        if a == "on" { router::on = true; router::last_shown.clear(); }
        else if a == "off" { router::on = false; }
        else if a.len > 0 && a != "status" { ui::error("usage: /router on | off | status"); return 0; }
        var c: u8[>..] = []; c.append(if router::cheap.len > 0 { router::cheap[..] } else { router::default_cheap(config::provider_label(cfg)) });
        var s: u8[>..] = []; s.append(if router::strong.len > 0 { router::strong[..] } else { cfg.model[..] });
        if !router::on { ui::info("router: off"); }
        else if c.len == 0 { ui::info(str("router: on, but no cheap model for ", config::provider_label(cfg), " (set router_cheap in config.json); using ", s)); }
        else { ui::info(str("router: on · cheap ", c, " · strong ", s)); }
        return 0;
    }
    // /local [model]
    var base: u8[>..] = [];
    local_base(cfg, base);
    if a.len == 0 {
        var ids: u8[>..] = [];
        guard local_models(base, ids) else { ui::error(str("no local model server at ", base, " (start it with `ollama serve`)")); return 0; }
        var out: u8[>..] = []; out.append(str("local models at ", base, ":"));
        each_split(ids, '\n') { guard it.len > 0; out.append(str("\n  ", if it == cfg.model && config::provider_label(cfg) == "local" { "* " } else { "  " }, it)); };
        out.append("\nswitch with /local <model>");
        ui::info(out);
        return 0;
    }
    guard a.len <= 128 && base.len <= 256 else { ui::error("model name or URL too long"); return 0; }
    config::use_provider(cfg, "local");
    cfg.base_url.clear(); cfg.base_url.append(base);
    cfg.model.clear(); cfg.model.append(a);
    let saved = config::save_default(cfg);
    ui::info(str("model: local · ", a, " @ ", base, if saved { "  (saved as default for new sessions)" } else { "" }));
    return 0;
}

// Base URL of the local server: the current one when already local, else the Ollama default.
fn local_base(cfg: const jc::Config&, out: u8[>..]&) {
    if config::provider_label(cfg) == "local" { out.append(cfg.base_url); } else { out.append(config::LOCAL_URL); }
}

// Model ids served at base (".../v1"), newline separated: Ollama's /api/tags, else OpenAI-style /models.
fn local_models(base: const u8[:], out: u8[>..]&) -> bool {
    var b: u8[>..] = []; b.append(base);
    while b.len > 0 && b[b.len - 1] == '/' { b.pop(); }
    var root: u8[>..] = []; root.append(b);
    if ends_with(root, "/v1") { root.resize(root.len - 3); }
    var any = false;
    var body: u8[>..] = [];
    let st = sys::http("GET", str(root, "/api/tags"), "", "", 3, body);
    if st >= 200 && st < 300 { any = collect(body, "models", "name", out); }
    if !any {
        body.clear();
        let st2 = sys::http("GET", str(b, "/models"), "", "", 3, body);
        if st2 >= 200 && st2 < 300 { any = collect(body, "data", "id", out); }
    }
    return any;
}

fn collect(body: const u8[:], arr: const u8[:], field: const u8[:], out: u8[>..]&) -> bool {
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(body, doc, dec);
    guard root else { return false; }
    let list = json::member(root, arr);
    guard list else { return false; }
    var any = false;
    json::each(list) { m =>
        let id, ok = json::as_string(json::member(m, field));
        guard ok && id.len > 0;
        out.append(id); out.push('\n'); any = true;
    };
    return any;
}

fn help(name: const u8[:], out: u8[>..]&) -> bool {
    if name == "effort" { out.append("/effort low | medium | high | off\nHow hard the model thinks. More effort costs more tokens. off = the model's own default. Only OpenRouter and OpenAI get it; other providers, the Anthropic API included, do not. Also \"effort\" in config.json."); return true; }
    if name == "budget" { out.append("/budget <usd> | off | status\nCap this session's spend. Once the session cost reaches the cap, jgoose stops before sending another model request. Also --budget <usd>, JGOOSE_BUDGET, or \"budget\" in config.json. /cost shows what is left."); return true; }
    if name == "router" { out.append("/router on | off | status\nPer request, use a cheap model for short simple prompts and the strong model (the current one) after tool errors, for long contexts, or for prompts about plan/design/debug/refactor. Also JGOOSE_ROUTER=1; config.json keys router, router_cheap, router_strong."); return true; }
    if name == "local" { out.append("/local [model]\nList the models of the local server (Ollama at http://localhost:11434, or JGOOSE_BASE_URL with --provider local), or switch to one. Local models need no API key and cost nothing."); return true; }
    return false;
}
