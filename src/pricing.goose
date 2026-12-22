// Model prices and context windows. OWNER: provider-cost lane. Keep signatures stable.
// Source: OpenRouter public catalog, cached at <cfg.home>/models_cache.json for 24h as
// {"fetched_at":<unix s>,"models":[["<openrouter id>",<context>,<usd per prompt token>,<usd per completion token>],...]}.
namespace pricing;
import std;
import os;
import json;
import src.types;
import src.sys;
import src.config;

struct Info { context: i64, prompt: f64, completion: f64 }

// Context window in tokens for cfg.model (0 if unknown).
fn context_window(cfg: const jc::Config&) -> i64 { return lookup(cfg).context; }

// USD for the given token counts with cfg.model's prices (0.0 if unknown).
fn cost(cfg: const jc::Config&, input_tokens: i64, output_tokens: i64) -> f64 {
    if config::provider_label(cfg) == "local" { return 0.0; }   // local models are free
    let i = lookup(cfg);
    return i.prompt * input_tokens + i.completion * output_tokens;
}

// OpenRouter id for cfg.model: as-is on OpenRouter, "openai/<id>" for direct OpenAI,
// "anthropic/<id with digit-digit '-' as '.'>" for direct Anthropic.
fn openrouter_id(cfg: const jc::Config&, out: u8[>..]&) {
    let m = cfg.model[..];
    if find(m, "/") >= 0 { out.append(m); return; }
    if cfg.provider == "anthropic" || cfg.provider == "claude" {
        out.append("anthropic/");
        var m = m;   // OpenRouter lists undated ids: drop a trailing "-YYYYMMDD"
        if m.len > 9 && m[m.len - 9] == '-' { var d = true; for c in m[m.len - 8..] { if !is_digit(c) { d = false; } } if d { m = m[..m.len - 9]; } }
        var i: i64 = 0;
        while i < m.len {
            let c = m[i];
            if c == '-' && i > 0 && i + 1 < m.len && is_digit(m[i - 1]) && is_digit(m[i + 1]) && (i + 2 >= m.len || !is_digit(m[i + 2])) { out.push('.'); }
            else { out.push(c); }
            i++;
        }
    } else {
        out.append("openai/"); out.append(m);
    }
}

fn nth(n: json::Node?, k: i64) -> json::Node? {
    guard n else { return null; }
    var i: i64 = 0;
    var c = n.first;
    while c {
        if i == k { return c; }
        i++;
        c .= c.next;
    }
    return null;
}

fn is_digit(c: u8) -> bool { return c >= '0' && c <= '9'; }

fn cache_path(cfg: const jc::Config&, out: u8[>..]&) {
    if cfg.home.len > 0 { out.append(cfg.home); out.append("/models_cache.json"); return; }
    var h: u8[>..] = [];
    if ::env("HOME", h) { out.append(h); out.append("/.jgoose/models_cache.json"); }
}

// Loads (refreshing if older than 24h or missing) the compact cache text into out.
// Set after a failed catalog fetch so later calls in this process do not refetch.
var fetch_failed = false;

fn load_cache(cfg: const jc::Config&, out: u8[>..]&) -> bool {
    var path: u8[>..] = [];
    cache_path(cfg, path);
    if path.len > 0 && ::read_file(path, out) {
        var doc: json::Node[>..] = []; var dec: u8[>..] = [];
        let root, _e = json::parse(out, doc, dec);
        let t, ok = json::as_f64(json::member(root, "fetched_at"));
        if ok && ::time() - t < 86400.0 { return true; }
    }
    guard !fetch_failed else { return out.len > 0; }
    var raw: u8[>..] = [];
    let status = sys::http("GET", "https://openrouter.ai/api/v1/models", "Accept: application/json\n", "", 20, raw);
    if status < 200 || status >= 300 { fetch_failed = true; return out.len > 0; }  // stale cache beats nothing
    var compact: u8[>..] = [];
    guard compact_catalog(raw, compact) else { fetch_failed = true; return out.len > 0; }
    if path.len > 0 { ::write_file_atomic(path, compact); }
    out.clear(); out.append(compact);
    return true;
}

fn compact_catalog(raw: const u8[:], out: u8[>..]&) -> bool {
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(raw, doc, dec);
    let data = json::member(root, "data");
    guard data else { return false; }
    out.append("{\"fetched_at\":"); json::format_int(out, ::time() as i64); out.append(",\"models\":[");
    var first = true;
    var c = data.first;
    while c {
        let id, has = json::as_string(json::member(c, "id"));
        if has {
            let ctx, _ = json::as_i64(json::member(c, "context_length"));
            let pr = json::member(c, "pricing");
            if !first { out.push(','); } first = false;
            out.push('['); json::format_string(out, id);
            out.push(','); json::format_int(out, ctx);
            out.push(','); json::format_number(out, price(json::member(pr, "prompt")));
            out.push(','); json::format_number(out, price(json::member(pr, "completion")));
            out.push(']');
        }
        c .= c.next;
    }
    out.append("]}");
    return true;
}

// Prices are decimal strings ("0.000003"); negative ("-1" = variable) counts as unknown.
fn price(n: json::Node?) -> f64 {
    let s, is_s = json::as_string(n);
    if is_s { let v, ok = ::parse_flt(s); if ok && v > 0.0 { return v; } return 0.0; }
    let v, ok = json::as_f64(n);
    if ok && v > 0.0 { return v; }
    return 0.0;
}

fn lookup(cfg: const jc::Config&) -> Info {
    var info = Info { context: 0, prompt: 0.0, completion: 0.0 };
    var id: u8[>..] = [];
    openrouter_id(cfg, id);
    var text: u8[>..] = [];
    guard load_cache(cfg, text) else { return info; }
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(text, doc, dec);
    let models = json::member(root, "models");
    guard models else { return info; }
    var c = models.first;
    while c {
        let mid, _ = json::as_string(nth(c, 0));
        if mid == id {
            let ctx, _a = json::as_i64(nth(c, 1));
            let p, _b = json::as_f64(nth(c, 2));
            let q, _c = json::as_f64(nth(c, 3));
            info.context = ctx; info.prompt = p; info.completion = q;
            return info;
        }
        c .= c.next;
    }
    return info;
}
