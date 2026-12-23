// Offline unit tests for src/pricing.goose, src/tools_websearch.goose, src/mcp_rpc.goose.
import std;
import os;
import json;
import src.types;
import src.pricing;
import src.tools_websearch;
import src.mcp_rpc;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }
fn eq(got: const u8[:], want: const u8[:], what: const u8[:]) {
    if got != want { print("FAIL ", what, "\n  got:  ", got, "\n  want: ", want); fails++; } else { print("ok   ", what); }
}

let DIR = "/tmp/jgoose-net_unit-test";

fn mkcfg(prov: const u8[:], model: const u8[:], home: const u8[:]) -> jc::Config {
    var c = jc::Config { provider: "", model: "", api_key: "", base_url: "", max_tokens: 0,
        cwd: "", home: "", session_id: "", auto_approve: false, mode: 0, verbose: false };
    c.provider.append(prov); c.model.append(model); c.home.append(home);
    return c;
}
fn oid(prov: const u8[:], model: const u8[:], want: const u8[:]) {
    let c = mkcfg(prov, model, DIR);
    var o: u8[>..] = []; pricing::openrouter_id(c, o);
    eq(o, want, str("openrouter_id ", prov, " ", model));
}
fn win(model: const u8[:], want: i64, what: const u8[:]) {
    let c = mkcfg("anthropic", model, DIR);
    let got = pricing::context_window(c);
    check(got == want, str("context_window ", model, " ", what, " (got ", got, ")"));
}
fn alias_win(model: const u8[:], want: i64) {
    let c = mkcfg("claude", model, DIR);
    let got = pricing::context_window(c);
    check(got == want, str("context_window claude ", model, " (got ", got, ")"));
}
fn enc(s: const u8[:], want: const u8[:]) { var o: u8[>..] = []; websearch::url_encode(s, o); eq(o, want, str("url_encode ", s)); }
fn dec(s: const u8[:], want: const u8[:]) { var o: u8[>..] = []; websearch::url_decode(s, o); eq(o, want, str("url_decode ", s)); }
fn cln(s: const u8[:], want: const u8[:]) { var o: u8[>..] = []; websearch::clean(s, o); eq(o, want, str("clean ", s)); }
fn rurl(s: const u8[:], want: const u8[:]) { var o: u8[>..] = []; websearch::real_url(s, o); eq(o, want, str("real_url ", s)); }

let HTML = """
<div class="result results_links"><a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fa%3Fx%3D1&amp;rut=abc">Example &amp; <b>Co</b></a>
<a class="result__snippet" href="x">The <b>best</b>   site</a></div>
<div class="result"><a class="result__a" href="https://duckduckgo.com/y.js?ad=1">Ad</a></div>
<div class="result"><a class="result__a" href="https://plain.org/">Plain</a></div>
<div class="result"><a class="result__a" href="//third.net/p">Third</a><a class="result__snippet" href="">s3</a></div>
""";

fn main() {
    make_dir(DIR);
    // ---------------- pricing ----------------
    oid("anthropic", "claude-sonnet-4-5", "anthropic/claude-sonnet-4.5");
    oid("anthropic", "claude-3-5-sonnet-20241022", "anthropic/claude-3.5-sonnet");
    oid("anthropic", "claude-opus-4-1-20250805", "anthropic/claude-opus-4.1");
    oid("anthropic", "claude-haiku-4", "anthropic/claude-haiku-4");
    oid("openai", "gpt-5", "openai/gpt-5");
    oid("openai", "x-ai/grok-4", "x-ai/grok-4");
    check(pricing::is_digit('0') && pricing::is_digit('9') && !pricing::is_digit('a') && !pricing::is_digit('/'), "is_digit");
    {
        var doc: json::Node[>..] = []; var d: u8[>..] = [];
        let root, _e = json::parse("[\"0.000003\",\"-1\",0.5,\"abc\",-2,null,\"0\"]", doc, d);
        check(pricing::price(pricing::nth(root, 0)) == 0.000003, "price string");
        check(pricing::price(pricing::nth(root, 1)) == 0.0, "price -1 unknown");
        check(pricing::price(pricing::nth(root, 2)) == 0.5, "price number");
        check(pricing::price(pricing::nth(root, 3)) == 0.0, "price garbage");
        check(pricing::price(pricing::nth(root, 4)) == 0.0, "price negative number");
        check(pricing::price(pricing::nth(root, 5)) == 0.0 && pricing::price(null) == 0.0, "price null");
        check(pricing::price(pricing::nth(root, 6)) == 0.0, "price zero");
        check(pricing::nth(root, 7) == null && pricing::nth(null, 0) == null, "nth out of range");
    }
    {
        var o: u8[>..] = [];
        check(!pricing::compact_catalog("{\"nope\":1}", o), "compact_catalog no data");
        o.clear();
        check(!pricing::compact_catalog("garbage", o), "compact_catalog garbage");
        o.clear();
        check(pricing::compact_catalog("{\"data\":[{\"id\":\"a/b\",\"context_length\":1000,\"pricing\":{\"prompt\":\"0.000002\",\"completion\":\"0.00001\"}},{\"noid\":1},{\"id\":\"c/d\",\"pricing\":{\"prompt\":\"-1\"}}]}", o), "compact_catalog ok");
        var doc: json::Node[>..] = []; var d: u8[>..] = [];
        let root, _e = json::parse(o, doc, d);
        let t, tok = json::as_f64(json::member(root, "fetched_at"));
        check(tok && ::time() - t < 5.0, "compact_catalog fetched_at now");
        let ms = json::member(root, "models");
        let m0 = pricing::nth(ms, 0); let m1 = pricing::nth(ms, 1);
        let id0, _a = json::as_string(pricing::nth(m0, 0));
        let c0, _b = json::as_i64(pricing::nth(m0, 1));
        let p0, _c = json::as_f64(pricing::nth(m0, 2));
        let q0, _d = json::as_f64(pricing::nth(m0, 3));
        check(id0 == "a/b" && c0 == 1000 && p0 == 0.000002 && q0 == 0.00001, "compact_catalog entry");
        let id1, _f = json::as_string(pricing::nth(m1, 0));
        let c1, _g = json::as_i64(pricing::nth(m1, 1));
        let p1, _h = json::as_f64(pricing::nth(m1, 2));
        check(id1 == "c/d" && c1 == 0 && p1 == 0.0 && pricing::nth(ms, 2) == null, "compact_catalog defaults + skips id-less");
    }
    {
        let c = mkcfg("anthropic", "claude-sonnet-4-5", DIR);
        var p: u8[>..] = []; pricing::cache_path(c, p);
        eq(p, str(DIR, "/models_cache.json"), "cache_path with home");
        let c2 = mkcfg("openai", "m", "");
        var p2: u8[>..] = []; pricing::cache_path(c2, p2);
        var h:  u8[>..] = []; ::env("HOME", h);
        eq(p2, str(h, "/.jgoose/models_cache.json"), "cache_path default");
        // fresh fixture cache: no network needed
        var fx: u8[>..] = [];
        fx.append("{\"fetched_at\":"); json::format_int(fx, ::time() as i64);
        fx.append(",\"models\":[[\"anthropic/claude-sonnet-4.5\",200000,0.000003,0.000015],[\"openai/gpt-5\",400000,0.00000125,0.00001]]}");
        ::write_file(p, fx);
        var txt: u8[>..] = [];
        check(pricing::load_cache(c, txt) && txt == fx, "load_cache fresh fixture");
        let i = pricing::lookup(c);
        check(i.context == 200000 && i.prompt == 0.000003 && i.completion == 0.000015, "lookup anthropic mapped id");
        check(pricing::context_window(c) == 200000, "context_window");
        let cost = pricing::cost(c, 1000000, 1000);
        check(cost > 3.0149 && cost < 3.0151, "cost");
        // 1M prompt tokens, 800k of them read from the cache (0.1x) and 100k written to it (1.25x)
        let cc = pricing::cost(c, 1000000, 0, 800000, 100000);
        check(cc > 0.9149 && cc < 0.9151, "cached tokens at their own prices");
        let o56 = mkcfg("anthropic", "claude-opus-5-6", DIR); let f51 = mkcfg("anthropic", "claude-fable-5-1", DIR);
        check(pricing::cache_read_rate(o56) == 0.05 && pricing::cache_read_rate(f51) == 0.025 && pricing::cache_read_rate(c) == 0.1, "cache read price per model");
        let g = mkcfg("openai", "gpt-5", DIR);
        check(pricing::context_window(g) == 400000, "context_window openai");
        let u = mkcfg("openai", "nope", DIR);
        check(pricing::context_window(u) == 0 && pricing::cost(u, 100, 100) == 0.0, "unknown model zero");
        // unlisted model: window of the closest older version in its family, prices stay unknown
        check(pricing::version_num("5.10") > pricing::version_num("5.9") && pricing::version_num("5") > pricing::version_num("4.9"), "version_num order");
        check(pricing::version_num("") == -1 && pricing::version_num("5.") == -1 && pricing::version_num("1.2.3") == -1 && pricing::version_num("5.5:batch") == -1 && pricing::version_num("latest") == -1, "version_num rejects");
        var fam: u8[>..] = [];
        fam.append("{\"fetched_at\":"); json::format_int(fam, ::time() as i64);
        fam.append(",\"models\":[[\"anthropic/claude-opus-6\",2000000,0.1,0.1],[\"anthropic/claude-opus-5.5:batch\",7,0.1,0.1],[\"anthropic/claude-opus-5\",900000,0.1,0.1],[\"anthropic/claude-opus-5.5\",1000000,0.1,0.1],[\"anthropic/claude-opus-4.5\",200000,0.1,0.1],[\"anthropic/claude-sonnet-4.5\",200000,0.1,0.1],[\"anthropic/claude-sonnet-5.5\",1000000,0.1,0.1],[\"anthropic/claude-haiku-4.5\",200000,0.1,0.1]]}");
        ::write_file(p, fam);
        win("claude-opus-5-5", 1000000, "listed");
        win("claude-opus-5-6", 1000000, "uses 5.5");
        win("claude-opus-4-6", 200000, "uses 4.5");
        win("claude-opus-4-1", 0, "only newer versions listed");
        win("claude-fable-5-2", 0, "family not listed");
        // claude CLI names without a version: window of the newest listed version of the family; "[1m]" names its own window
        alias_win("opus", 2000000);
        alias_win("sonnet", 1000000);
        alias_win("haiku", 200000);
        alias_win("opus[1m]", 1000000);
        alias_win("claude-opus-4-5[1m]", 1000000);
        alias_win("nope", 0);
        alias_win("claude", 0);
        let nw = mkcfg("anthropic", "claude-opus-5-6", DIR);
        check(pricing::cost(nw, 1000000, 1000000) == 0.0, "unlisted model price stays unknown");
        // stale cache + fetch disabled (no network): stale data is still used
        pricing::fetch_failed = true;
        var st: u8[>..] = [];
        st.append("{\"fetched_at\":1,\"models\":[[\"openai/old\",123,0.0,0.0]]}");
        ::write_file(p, st);
        let o = mkcfg("openai", "old", DIR);
        check(pricing::context_window(o) == 123, "stale cache used when fetch failed");
        let e = mkcfg("openai", "old", str(DIR, "/empty"));
        var t2: u8[>..] = [];
        check(!pricing::load_cache(e, t2) && pricing::context_window(e) == 0, "no cache + fetch failed -> unknown");
    }
    // ---------------- websearch ----------------
    check(websearch::hexv('0') == 0 && websearch::hexv('a') == 10 && websearch::hexv('F') == 15 && websearch::hexv('g') == -1, "hexv");
    enc("a b", "a+b");
    enc("AZaz09-_.~", "AZaz09-_.~");
    enc("x&y=z/é", "x%26y%3Dz%2F%C3%A9");
    dec("a+b%20c", "a b c");
    dec("%41%4a%4A", "AJJ");
    dec("100%", "100%");
    dec("%4", "%4");
    dec("%zz", "%zz");
    dec("%C3%A9", "é");
    cln("<b>Hi</b>   there\n\tyou", "Hi there you");
    cln("  lead", "lead");
    cln("a &amp; b &lt;c&gt; &quot;q&quot; &#39;s&#x27; &copy;", "a & b <c> \"q\" 's' &copy;");
    cln("x<unterminated", "x");
    rurl("//duckduckgo.com/l/?uddg=https%3A%2F%2Fex.com%2Fp%3Fa%3D1&amp;rut=z", "https://ex.com/p?a=1");
    rurl("//ex.com/a", "https://ex.com/a");
    rurl("https://ex.com/", "https://ex.com/");
    {
        var o: u8[>..] = [];
        let n = websearch::parse(HTML, 10, o);
        check(n == 3, "parse count skips ads");
        eq(o, "1. Example & Co\n   https://example.com/a?x=1\n   The best site\n2. Plain\n   https://plain.org/\n3. Third\n   https://third.net/p\n   s3\n", "parse output");
        var o2: u8[>..] = [];
        check(websearch::parse(HTML, 1, o2) == 1 && find(o2, "Plain") < 0, "parse max");
        var o3: u8[>..] = [];
        check(websearch::parse("<html>none</html>", 5, o3) == 0 && o3.len == 0, "parse none");
    }
    {
        var doc: json::Node[>..] = []; var d: u8[>..] = [];
        let root, _e = json::parse("{\"query\":\"  \"}", doc, d);
        var o: u8[>..] = [];
        check(!websearch::run(root, o) && o == "missing 'query'", "run missing query (offline)");
    }
    // ---------------- mcp_rpc ----------------
    {
        var o: u8[>..] = [];
        mcprpc::shell_quote(o, "it's $x"); eq(o, "'it'\\''s $x'", "shell_quote");
        o.clear(); mcprpc::shell_quote(o, ""); eq(o, "''", "shell_quote empty");
        o.clear(); mcprpc::sanitize(o, "a.b c-d_E9/é"); eq(o, "a_b_c-d_E9___", "sanitize");
        o.clear(); check(mcprpc::raw_member("{\"a\":1,\"b\": {\"c\":[1,2]} ,\"d\":\"x\"}", "b", o), "raw_member found"); eq(o, "{\"c\":[1,2]}", "raw_member value");
        o.clear(); check(mcprpc::raw_member(" {\"d\":\"x\"}", "d", o) && o == "\"x\"", "raw_member string, leading ws");
        o.clear(); check(!mcprpc::raw_member("{\"a\":1}", "z", o), "raw_member absent");
        o.clear(); check(!mcprpc::raw_member("[1]", "a", o), "raw_member not object");
        o.clear(); check(!mcprpc::raw_member("", "a", o), "raw_member empty");
        o.clear(); check(mcprpc::raw_member("{\"x\":{\"a\":5},\"a\":6}", "a", o) && o == "6", "raw_member top-level only");
        check(mcprpc::msg_id("{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}") == 7, "msg_id int");
        check(mcprpc::msg_id("{\"id\":\"7\"}") == -1, "msg_id string");
        check(mcprpc::msg_id("{\"method\":\"x\"}") == -1, "msg_id absent");
        check(mcprpc::msg_id("{\"id\":null}") == -1, "msg_id null");
        check(mcprpc::msg_id("nope") == -1, "msg_id garbage");
        let sse = "event: message\r\ndata: {\"method\":\"notify\"}\r\n\r\ndata: {\"id\":3,\r\ndata: \"result\":1}\r\n\r\ndata: {\"id\":4}";
        o.clear(); check(mcprpc::sse_pick(sse, 3, o), "sse_pick by id"); eq(o, "{\"id\":3,\n\"result\":1}", "sse_pick multi-line data");
        o.clear(); check(mcprpc::sse_pick(sse, 4, o) && o == "{\"id\":4}", "sse_pick last event without blank line");
        o.clear(); check(mcprpc::sse_pick(sse, -1, o) && o == "{\"method\":\"notify\"}", "sse_pick first");
        o.clear(); check(!mcprpc::sse_pick(sse, 9, o) && o.len == 0, "sse_pick missing");
        o.clear(); check(!mcprpc::sse_pick("", -1, o), "sse_pick empty");
        o.clear(); mcprpc::curl_quote(o, "a\\b\"c\nd\re\tf\x01g"); eq(o, "\"a\\\\b\\\"c\\nd\\re\\tf g\"", "curl_quote");
        o.clear(); mcprpc::curl_config(o, "http://h/mcp", "Authorization: Bearer t\n\n  X-A: 1  \n", "sid1", "{\"x\":\"y\"}", 30);
        eq(o, "silent\nshow-error\nrequest = \"POST\"\ndump-header = \"-\"\nmax-time = 30\nheader = \"Content-Type: application/json\"\nheader = \"Accept: application/json, text/event-stream\"\nheader = \"MCP-Protocol-Version: 2025-06-18\"\nheader = \"Mcp-Session-Id: sid1\"\nheader = \"Authorization: Bearer t\"\nheader = \"X-A: 1\"\ndata-binary = \"{\\\"x\\\":\\\"y\\\"}\"\nurl = \"http://h/mcp\"\n", "curl_config");
        o.clear(); mcprpc::curl_config(o, "u", "", "", "", 5);
        check(find(o, "Mcp-Session-Id") < 0 && find(o, "max-time = 5\n") >= 0, "curl_config no sid");
        var hd: u8[>..] = []; var bd: u8[>..] = [];
        check(mcprpc::split_response("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nMcp-Session-Id: s\r\n\r\n{\"id\":1}", hd, bd) == 200, "split_response status after 100");
        eq(hd, "HTTP/1.1 200 OK\r\nMcp-Session-Id: s", "split_response header"); eq(bd, "{\"id\":1}", "split_response body");
        hd.clear(); bd.clear();
        check(mcprpc::split_response("HTTP/2 404\n\nnot found", hd, bd) == 404 && bd == "not found", "split_response LF");
        hd.clear(); bd.clear();
        check(mcprpc::split_response("garbage", hd, bd) == 0 && bd == "garbage" && hd.len == 0, "split_response none");
        hd.clear(); bd.clear();
        check(mcprpc::split_response("HTTP/1.1 204 No Content", hd, bd) == 204 && bd.len == 0, "split_response headers only");
    }
    if fails > 0 { print(fails, " FAILED"); exit(1); }
    print("ALL PASS");
}
