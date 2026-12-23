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

// Context window in tokens for cfg.model (0 if unknown). A model the catalog does not list yet gets the window of
// the closest older version in its family, and a Claude CLI name without a version ("sonnet") that of the newest
// listed one; their prices stay unknown.
fn context_window(cfg: const jc::Config&) -> i64 {
    if config::context_window > 0 { return config::context_window; }   // the user's own figure wins
    if cfg.provider == "claude" && ends_with(cfg.model, "[1m]") { return 1000000; }   // the CLI's name for the 1M window
    let win = lookup(cfg).context;
    if win > 0 { return win; }
    if config::provider_label(cfg) == "local" { return 0; }   // local windows depend on the local setup
    return family_window(cfg);
}

// Sortable number for "N" or "N.M", -1 for anything else.
fn version_num(s: const u8[:]) -> i64 {
    guard s.len > 0 && s.len <= 7 && is_digit(s[0]) && is_digit(s[s.len - 1]) else { return -1; }
    var major: i64 = 0; var minor: i64 = 0; var dot = false;
    for c in s {
        if c == '.' { if dot { return -1; } dot = true; }
        else if !is_digit(c) { return -1; }
        else if dot { minor = minor * 10 + (c - '0'); }
        else { major = major * 10 + (c - '0'); }
    }
    return major * 1000000 + minor;
}

// Window of the newest listed "<family>-<version>" older than cfg.model (0 if none). A Claude CLI name without a
// version takes the newest of all.
fn family_window(cfg: const jc::Config&) -> i64 {
    var id: u8[>..] = [];
    let bare = cfg.provider == "claude" && find(cfg.model, "-") < 0 && find(cfg.model, "/") < 0;
    if bare { id.append(str("anthropic/claude-", cfg.model, "-")); } else { openrouter_id(cfg, id); }
    let dash = rfind(id, "-");
    guard dash > 0 else { return 0; }
    let want = if bare { version_num("9999999") } else { version_num(id[dash + 1..]) };
    guard want >= 0 else { return 0; }
    var text: u8[>..] = [];
    guard load_cache(cfg, text) else { return 0; }
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(text, doc, dec);
    let models = json::member(root, "models");
    guard models else { return 0; }
    var best: i64 = -1; var win: i64 = 0;
    var c = models.first;
    while c {
        let mid, _ = json::as_string(nth(c, 0));
        if starts_with(mid, id[..dash + 1]) {
            let v = version_num(mid[dash + 1..]);
            let ctx, _a = json::as_i64(nth(c, 1));
            if v > best && v < want && ctx > 0 { best = v; win = ctx; }
        }
        c .= c.next;
    }
    return win;
}

// What Anthropic charges for reading cached prompt tokens, as a share of the prompt price. Writing them costs 1.25x (5 minutes).
let CACHE_WRITE: f64 = 1.25;
fn cache_read_rate(cfg: const jc::Config&) -> f64 {
    var id: u8[>..] = []; openrouter_id(cfg, id);
    for v in ["fable-5.1", "fable-5.2", "mythos-5.1", "mythos-5.2"] { if ends_with(id, v) { return 0.025; } }
    for v in ["opus-5.5", "opus-5.6", "sonnet-5.5", "sonnet-5.6"] { if ends_with(id, v) { return 0.05; } }
    return 0.1;
}

// USD for the given token counts with cfg.model's prices (0.0 if unknown). input_tokens counts the whole prompt;
// cache_read and cache_write are the parts of it that Anthropic read from or wrote to its prompt cache.
fn cost(cfg: const jc::Config&, input_tokens: i64, output_tokens: i64, cache_read: i64 = 0, cache_write: i64 = 0) -> f64 {
    if config::provider_label(cfg) == "local" { return 0.0; }   // local models are free
    let i = lookup(cfg);
    let plain = input_tokens - cache_read - cache_write;
    var sum = i.prompt * plain + i.completion * output_tokens;
    if cache_read > 0 { sum += i.prompt * cache_read_rate(cfg) * cache_read; }
    if cache_write > 0 { sum += i.prompt * CACHE_WRITE * cache_write; }
    return sum;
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
    // A local model is not in the OpenRouter list, so nothing is downloaded for it: no request leaves the machine
    // and the first start does not wait for one.
    if config::provider_label(cfg) == "local" { return false; }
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
