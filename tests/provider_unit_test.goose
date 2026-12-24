// Offline unit tests for src/provider.goose: request bodies, SSE event parsing, errors, redaction.
import std;
import os;
import json;
import src.types;
import src.provider;
import src.dbglog;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }
fn eq(got: const u8[:], want: const u8[:], what: const u8[:]) {
    if got != want { print("FAIL ", what, "\n  got:  ", got, "\n  want: ", want); fails++; } else { print("ok   ", what); }
}

fn mkcfg(prov: const u8[:], base: const u8[:], maxt: i64) -> jc::Config {
    var c = jc::Config { provider: "", model: "m1", api_key: "", base_url: "", max_tokens: maxt,
        cwd: "", home: "/tmp/jgoose-provider_unit-test", session_id: "", auto_approve: false, mode: 0, verbose: false };
    c.provider.append(prov); c.base_url.append(base);
    return c;
}
fn blk(kind: u8, id: const u8[:], name: const u8[:], text: const u8[:], is_error: bool) -> jc::Block {
    return jc::Block { kind: kind, is_error: is_error, id: id, name: name, text: text };
}

// Runs a sequence of SSE data payloads through sse_dispatch and flush; summarizes blocks.
fn run_events(anthropic: bool, events: const u8[:][:], summary: u8[>..]&, p: provider::Parser&, perr: u8[>..]&) {
    var id:     u8[>..]        = []; var name: u8[>..] = []; var text: u8[>..] = [];
    var blocks: jc::Block[>..] = [];
    for e in events { provider::sse_dispatch(anthropic, e, p, id, name, text, blocks, perr); }
    provider::flush(p, id, name, text, blocks);
    for b in blocks { format(summary, "[", b.kind, "|", b.id, "|", b.name, "|", b.text, "]"); }
}
fn newp() -> provider::Parser { return provider::Parser { kind: -1, index: -1, in_tok: 0, out_tok: 0, failed: false, cost: 0.0, has_cost: false }; }

fn main() {
    // ---- anthropic_body ----
    {
        var h:  jc::Msg[>..]   = [];
        var b1: jc::Block[>..] = [];
        b1.push(blk(jc::TEXT, "", "", "hi", false));
        b1.push(blk(jc::IMAGE, "p.png", "image/png", "QUJD", false));
        h.push(jc::Msg { role: jc::USER, blocks: copy(b1) });
        var b2: jc::Block[>..] = [];
        b2.push(blk(jc::THINKING, "", "", "hmm", false));
        b2.push(blk(jc::TEXT, "", "", "", false));
        b2.push(blk(jc::TOOL_USE, "t1", "ls", "{\"path\":\".\"}", false));
        b2.push(blk(jc::TOOL_USE, "t2", "ls", "not json", false));
        h.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(b2) });
        var b3: jc::Block[>..] = [];
        b3.push(blk(jc::TOOL_RESULT, "t1", "", "", true));
        h.push(jc::Msg { role: jc::USER, blocks: copy(b3) });
        var b4: jc::Block[>..] = [];
        b4.push(blk(jc::THINKING, "", "", "only thinking", false));
        h.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(b4) });
        let cfg = mkcfg("anthropic", "", 0);
        var out: u8[>..] = [];
        provider::anthropic_body(cfg, "sys", "[{\"name\":\"ls\"}]", h, out);
        eq(out, "{\"model\":\"m1\",\"max_tokens\":8192,\"stream\":true,\"system\":\"sys\",\"tools\":[{\"name\":\"ls\"}],\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"hi\"},{\"type\":\"image\",\"source\":{\"type\":\"base64\",\"media_type\":\"image/png\",\"data\":\"QUJD\"}}]},{\"role\":\"assistant\",\"content\":[{\"type\":\"tool_use\",\"id\":\"t1\",\"name\":\"ls\",\"input\":{\"path\":\".\"}},{\"type\":\"tool_use\",\"id\":\"t2\",\"name\":\"ls\",\"input\":{}}]},{\"role\":\"user\",\"content\":[{\"type\":\"tool_result\",\"tool_use_id\":\"t1\",\"content\":\"(no output)\",\"is_error\":true}]}]}", "anthropic_body full");
        var doc: json::Node[>..] = []; var dec: u8[>..] = [];
        let root, _e = json::parse(out, doc, dec);
        check(root != null, "anthropic_body is valid json");
        var o2: u8[>..] = []; var empty: jc::Msg[>..] = [];
        let c100 = mkcfg("anthropic", "", 100); provider::anthropic_body(c100, "", "[]", empty, o2);
        eq(o2, "{\"model\":\"m1\",\"max_tokens\":100,\"stream\":true,\"messages\":[]}", "anthropic_body minimal");
    }
    // ---- valid_object ----
    check(provider::valid_object("{\"a\":1}"), "valid_object object");
    check(provider::valid_object("  {}"), "valid_object spaced");
    check(!provider::valid_object("[1]"), "valid_object array");
    check(!provider::valid_object("{bad"), "valid_object malformed");
    check(!provider::valid_object(""), "valid_object empty");
    // ---- openai_tools ----
    {
        var out: u8[>..] = []; var err: u8[>..] = [];
        check(provider::openai_tools("[{\"name\":\"ls\",\"description\":\"list \\\"x\\\"\",\"input_schema\":{\"type\":\"object\"},\"extra\":[1]}]", out, err), "openai_tools ok");
        eq(out, "[{\"type\":\"function\",\"function\":{\"name\":\"ls\",\"description\":\"list \\\"x\\\"\",\"parameters\":{\"type\":\"object\"}}}]", "openai_tools shape");
        var o2: u8[>..] = []; var e2: u8[>..] = [];
        check(!provider::openai_tools("[{\"name\":", o2, e2) && starts_with(e2, "provider: bad tools json"), "openai_tools bad json");
    }
    // ---- openai_body ----
    {
        var h:  jc::Msg[>..]   = [];
        var b1: jc::Block[>..] = [];
        b1.push(blk(jc::TEXT, "", "", "hi", false));
        h.push(jc::Msg { role: jc::USER, blocks: copy(b1) });
        var b2: jc::Block[>..] = [];
        b2.push(blk(jc::THINKING, "", "", "hmm", false));
        b2.push(blk(jc::TEXT, "", "", "ok", false));
        b2.push(blk(jc::TOOL_USE, "c1", "ls", "", false));
        h.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(b2) });
        var b3: jc::Block[>..] = [];
        b3.push(blk(jc::TOOL_RESULT, "c1", "", "boom", true));
        b3.push(blk(jc::TEXT, "", "", "more", false));
        h.push(jc::Msg { role: jc::USER, blocks: copy(b3) });
        var b4: jc::Block[>..] = [];
        b4.push(blk(jc::TEXT, "", "", "see", false));
        b4.push(blk(jc::IMAGE, "x", "image/png", "QUJD", false));
        h.push(jc::Msg { role: jc::USER, blocks: copy(b4) });
        var out: u8[>..] = []; var err: u8[>..] = [];
        let c50 = mkcfg("openai", "", 50); check(provider::openai_body(c50, "sys", "[]", h, out, err), "openai_body ok");
        {   // arguments that were cut off or are not an object are sent as {}: a request with broken arguments is refused
            var hb: jc::Msg[>..]   = [];
            var ub: jc::Block[>..] = []; ub.push(blk(jc::TEXT, "", "", "hi", false));
            hb.push(jc::Msg { role: jc::USER, blocks: copy(ub) });
            var ab: jc::Block[>..] = [];
            ab.push(blk(jc::TOOL_USE, "c1", "ls", "{\"path\":\"a", false));
            ab.push(blk(jc::TOOL_USE, "c2", "ls", "[1]", false));
            ab.push(blk(jc::TOOL_USE, "c3", "ls", "{\"path\":\"b\"}", false));
            hb.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(ab) });
            var ob: u8[>..] = []; var eb: u8[>..] = [];
            provider::openai_body(c50, "", "[]", hb, ob, eb);
            check(find(ob, "\"name\":\"ls\",\"arguments\":\"{}\"}},{\"id\":\"c2\"") >= 0, "openai_body: cut-off arguments become {}");
            check(find(ob, "\"id\":\"c2\",\"type\":\"function\",\"function\":{\"name\":\"ls\",\"arguments\":\"{}\"") >= 0, "openai_body: arguments that are not an object become {}");
            check(find(ob, "\"arguments\":\"{\\\"path\\\":\\\"b\\\"}\"") >= 0, "openai_body: valid arguments are kept");
        }
        eq(out, "{\"model\":\"m1\",\"max_completion_tokens\":50,\"stream\":true,\"stream_options\":{\"include_usage\":true},\"messages\":[{\"role\":\"system\",\"content\":\"sys\"},{\"role\":\"user\",\"content\":\"hi\"},{\"role\":\"assistant\",\"content\":\"ok\",\"tool_calls\":[{\"id\":\"c1\",\"type\":\"function\",\"function\":{\"name\":\"ls\",\"arguments\":\"{}\"}}]},{\"role\":\"tool\",\"tool_call_id\":\"c1\",\"content\":\"Error: boom\"},{\"role\":\"user\",\"content\":\"more\"},{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"see\"},{\"type\":\"image_url\",\"image_url\":{\"url\":\"data:image/png;base64,QUJD\"}}]}]}", "openai_body full");
        var o2: u8[>..] = []; var e2: u8[>..] = []; var empty: jc::Msg[>..] = [];
        let c7 = mkcfg("openai", "https://openrouter.ai/api/v1", 7); check(provider::openai_body(c7, "", "[{\"name\":\"a\"}]", empty, o2, e2), "openai_body openrouter ok");
        eq(o2, "{\"model\":\"m1\",\"max_tokens\":7,\"stream\":true,\"stream_options\":{\"include_usage\":true},\"usage\":{\"include\":true},\"tools\":[{\"type\":\"function\",\"function\":{\"name\":\"a\"}}],\"messages\":[]}", "openai_body openrouter");
        var o3: u8[>..] = []; var e3: u8[>..] = [];
        let c0 = mkcfg("openai", "", 0); check(!provider::openai_body(c0, "", "[{x", empty, o3, e3) && e3.len > 0, "openai_body bad tools fails");
        var o4: u8[>..] = []; var e4: u8[>..] = [];
        let c9 = mkcfg("openai", "https://api.openai.com/v1", 9); provider::openai_body(c9, "", "", empty, o4, e4);
        check(find(o4, "\"max_completion_tokens\":9") >= 0, "openai_body api.openai.com uses max_completion_tokens");
    }
    // ---- prompt caching ----
    {
        var h: jc::Msg[>..] = [];
        for t in ["one", "two", "three"] {
            var u: jc::Block[>..] = []; u.push(blk(jc::TEXT, "", "", t, false)); h.push(jc::Msg { role: jc::USER, blocks: copy(u) });
            var a: jc::Block[>..] = []; a.push(blk(jc::TEXT, "", "", "ok", false)); h.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(a) });
        }
        let c = mkcfg("anthropic", "", 100);
        var plain:  u8[>..] = []; provider::anthropic_body(c, "sys", "[{\"name\":\"ls\"}]", h, plain);
        var marked: u8[>..] = []; provider::anthropic_body(c, "sys", "[{\"name\":\"ls\"}]", h, marked, true);
        check(find(plain, "cache_control") < 0, "no cache marks by default (Claude CLI body)");
        let mk = "\"cache_control\":{\"type\":\"ephemeral\"}";
        check(find(marked, str("\"system\":[{\"type\":\"text\",\"text\":\"sys\",", mk, "}]")) >= 0, "system carries a cache mark");
        check(find(marked, "\"text\":\"one\"}") >= 0 && find(marked, str("\"text\":\"two\",", mk, "}")) >= 0 && find(marked, str("\"text\":\"three\",", mk, "}")) >= 0, "the last two user messages carry cache marks");
        var doc: json::Node[>..] = []; var dec: u8[>..] = []; let root, _e = json::parse(marked, doc, dec);
        check(root != null, "marked body is valid json");
        check(provider::caches("[{\"name\":\"ls\"}]") && !provider::caches("[]"), "only requests with tools are cached");
        var o1: u8[>..] = []; var e1: u8[>..] = [];
        var orc = mkcfg("openai", "https://openrouter.ai/api/v1", 7); orc.model.clear(); orc.model.append("anthropic/claude-x");
        provider::openai_body(orc, "", "[{\"name\":\"a\"}]", h, o1, e1);
        check(find(o1, mk) >= 0, "OpenRouter Claude request asks for caching");
    }
    // ---- anthropic events ----
    {
        var p = newp(); var s: u8[>..] = []; var perr: u8[>..] = [];
        run_events(true, [
            "{\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":10,\"cache_read_input_tokens\":5,\"cache_creation_input_tokens\":2,\"output_tokens\":1}}}",
            "{\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"thinking\"}}",
            "{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"th\"}}",
            "{\"type\":\"content_block_stop\"}",
            "{\"type\":\"content_block_start\",\"content_block\":{\"type\":\"text\",\"text\":\"\"}}",
            "{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"Hel\"}}",
            "{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"lo\"}}",
            "{\"type\":\"content_block_stop\"}",
            "{\"type\":\"content_block_start\",\"content_block\":{\"type\":\"tool_use\",\"id\":\"tu1\",\"name\":\"bash\"}}",
            "{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"a\\\":\"}}",
            "{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"1}\"}}",
            "{\"type\":\"content_block_stop\"}",
            "{\"type\":\"content_block_start\",\"content_block\":{\"type\":\"tool_use\",\"id\":\"tu2\",\"name\":\"ls\"}}",
            "{\"type\":\"content_block_stop\"}",
            "{\"type\":\"message_delta\",\"usage\":{\"output_tokens\":42}}",
            "{\"type\":\"message_stop\"}",
            "[DONE]", "", "not json"], s, p, perr);
        print("\n");
        eq(s, "[3|||th][0|||Hello][1|tu1|bash|{\"a\":1}][1|tu2|ls|{}]", "anthropic events blocks");
        check(p.in_tok == 17 && p.out_tok == 42, "anthropic usage tokens");
        check(p.cache_read == 5 && p.cache_write == 2, "cached tokens are counted apart");
        check(!p.failed, "anthropic no failure");
        var p2 = newp(); var s2: u8[>..] = []; var perr2: u8[>..] = [];
        run_events(true, ["{\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\"}}"], s2, p2, perr2);
        check(p2.failed && find(perr2, "overloaded_error") >= 0, "anthropic error event");
        // text delta without block start; unknown block type flushes
        var p3 = newp(); var s3: u8[>..] = []; var perr3: u8[>..] = [];
        run_events(true, ["{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"x\"}}",
            "{\"type\":\"content_block_start\",\"content_block\":{\"type\":\"redacted_thinking\"}}",
            "{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"y\"}}"], s3, p3, perr3);
        print("\n");
        eq(s3, "[0|||x][0|||y]", "anthropic implicit text + unknown block");
    }
    // ---- openai events ----
    {
        var p = newp(); var s: u8[>..] = []; var perr: u8[>..] = [];
        run_events(false, [
            "{\"choices\":[{\"delta\":{\"reasoning_content\":\"r1\"}}]}",
            "{\"choices\":[{\"delta\":{\"reasoning\":\"r2\"}}]}",
            "{\"choices\":[{\"delta\":{\"content\":\"Hi\"}}]}",
            "{\"choices\":[{\"delta\":{\"content\":\"!\"}}]}",
            "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"c1\",\"function\":{\"name\":\"ls\",\"arguments\":\"\"}}]}}]}",
            "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"{\\\"p\\\"\"}}]}}]}",
            "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\":1}\"}}]}}]}",
            "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":1,\"id\":\"c2\",\"function\":{\"name\":\"rd\",\"arguments\":\"{}\"}}]}}]}",
            "{\"choices\":[{\"delta\":{},\"finish_reason\":\"tool_calls\"}]}",
            "{\"choices\":[],\"usage\":{\"prompt_tokens\":11,\"completion_tokens\":4,\"cost\":0.25}}",
            "[DONE]"], s, p, perr);
        print("\n");
        eq(s, "[3|||r1r2][0|||Hi!][1|c1|ls|{\"p\":1}][1|c2|rd|{}]", "openai events blocks");
        check(p.in_tok == 11 && p.out_tok == 4 && p.has_cost && p.cost == 0.25, "openai usage + cost");
        // calls without index, distinguished by id; plus two calls in one chunk
        var p2 = newp(); var s2: u8[>..] = []; var perr2: u8[>..] = [];
        run_events(false, [
            "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"id\":\"a\",\"function\":{\"name\":\"x\",\"arguments\":\"{}\"}}]}}]}",
            "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"id\":\"b\",\"function\":{\"name\":\"y\"}}]}}]}",
            "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"c\",\"function\":{\"name\":\"z\",\"arguments\":\"{}\"}},{\"index\":1,\"id\":\"d\",\"function\":{\"name\":\"w\",\"arguments\":\"{}\"}}]}}]}"], s2, p2, perr2);
        eq(s2, "[1|a|x|{}][1|b|y|{}][1|c|z|{}][1|d|w|{}]", "openai calls by id / multi per chunk");
        var p3 = newp(); var s3: u8[>..] = []; var perr3: u8[>..] = [];
        run_events(false, ["{\"error\":{\"message\":\"bad\"}}"], s3, p3, perr3);
        check(p3.failed && find(perr3, "bad") >= 0 && !p3.has_cost, "openai error event");
    }
    // ---- flush / begin ----
    {
        var p = newp(); var id: u8[>..] = []; var name: u8[>..] = []; var text: u8[>..] = []; var blocks: jc::Block[>..] = [];
        provider::flush(p, id, name, text, blocks);
        check(blocks.len == 0 && p.kind == -1, "flush nothing");
        provider::begin(p, jc::TEXT, id, name, text, blocks);
        provider::flush(p, id, name, text, blocks);
        check(blocks.len == 0, "flush empty text dropped");
        provider::begin(p, jc::TEXT, id, name, text, blocks); text.append("a");
        provider::begin(p, jc::TEXT, id, name, text, blocks); text.append("b");
        provider::begin(p, jc::THINKING, id, name, text, blocks);
        check(blocks.len == 1 && p.kind == jc::THINKING && text.len == 0, "begin same kind continues, new kind flushes");
    }
    // ---- nth ----
    {
        var doc: json::Node[>..] = []; var dec: u8[>..] = [];
        let root, _e = json::parse("[10,20]", doc, dec);
        let v, _ = json::as_i64(provider::nth(root, 1));
        check(v == 20 && provider::nth(root, 2) == null && provider::nth(null, 0) == null, "nth");
    }
    // ---- short_error ----
    {
        var o: u8[>..] = [];
        provider::short_error("{\"error\":{\"message\":\"m\",\"metadata\":{\"raw\":\"upstream\"}}}", o); eq(o, "upstream", "short_error raw");
        o.clear(); provider::short_error("{\"error\":{\"message\":\"rate limited\"}}", o); eq(o, "rate limited", "short_error message");
        o.clear(); provider::short_error("<html>oops</html>", o); eq(o, "<html>oops</html>", "short_error body");
        var big: u8[>..] = []; for i in 0..600 { big.push('x'); }
        o.clear(); provider::short_error(big, o); check(o.len == 503 && ends_with(o, "…"), "short_error truncates");
        o.clear(); provider::short_error("", o); eq(o, "", "short_error empty");
    }
    // ---- tok_char / lower / starts_ci ----
    check(provider::tok_char('a') && provider::tok_char('-') && provider::tok_char('.') && !provider::tok_char(' ') && !provider::tok_char('"'), "tok_char");
    check(provider::lower('A') == 'a' && provider::lower('z') == 'z' && provider::lower('1') == '1', "lower");
    check(provider::starts_ci("BeArEr x", "bearer") && !provider::starts_ci("be", "bearer") && !provider::starts_ci("bxarer", "bearer"), "starts_ci");
    // ---- redact ----
    {
        var o: u8[>..] = [];
        provider::redact("key sk-abcdefghijkl end", o); eq(o, "key sk-*** end", "redact sk key");
        o.clear(); provider::redact("sk-short", o); eq(o, "sk-short", "redact short sk kept");
        o.clear(); provider::redact("task-abcdefghijkl", o); eq(o, "task-abcdefghijkl", "redact sk inside word kept");
        o.clear(); provider::redact("Authorization: Bearer abc.def", o); eq(o, "Authorization: Bearer ***", "redact auth header");
        o.clear(); provider::redact("bearer xyz", o); eq(o, "bearer ***", "redact bearer");
        o.clear(); provider::redact("{\"api_key\": \"s3cr et\",\"x\":1}", o); eq(o, "{\"api_key\": \"***\",\"x\":1}", "redact json api_key");
        o.clear(); provider::redact("x-api-key: abc\nnext", o); eq(o, "x-api-key: ***\nnext", "redact x-api-key");
        o.clear(); provider::redact("token=abc&b=1", o); eq(o, "token=***", "redact token=");
        o.clear(); provider::redact("max_tokens: 5, input_tokens=3", o); eq(o, "max_tokens: 5, input_tokens=3", "redact leaves *_tokens");
        o.clear(); provider::redact("token count", o); eq(o, "token count", "redact word token");
    }
    // ---- retryable ----
    check(provider::retryable("provider: HTTP 429: slow") && provider::retryable("provider: HTTP 529: x") && provider::retryable("provider: transport error: x"), "retryable yes");
    check(!provider::retryable("provider: HTTP 400: bad") && !provider::retryable("cancelled") && !provider::retryable(""), "retryable no");

    // ---- the debug log's URL: nothing that can hold a secret ----
    {
        var u: u8[>..] = [];
        dbglog::clean_url("https://api.openai.com/v1/chat/completions", u); eq(u, "https://api.openai.com/v1/chat/completions", "clean_url keeps a well-known API route");
        u.clear(); dbglog::clean_url("https://gateway.example/sk-SECRET123/v1/chat/completions?key=abc", u);
        eq(u, "https://gateway.example/*/v1/chat/completions", "clean_url hides a token in the path and the query");
        u.clear(); dbglog::clean_url("https://user:pw@host:8080/openai/deployments/SECRET#frag", u); eq(u, "https://host:8080/openai/*/*", "clean_url drops user:password and the fragment");
        u.clear(); dbglog::clean_url("http://localhost:11434", u); eq(u, "http://localhost:11434", "clean_url of a bare origin");
        u.clear(); dbglog::clean_url("http://localhost:11434/v1/", u); eq(u, "http://localhost:11434/v1/", "clean_url keeps a trailing slash");
    }

    if fails > 0 { print(fails, " FAILED"); exit(1); }
    print("ALL PASS");
}
