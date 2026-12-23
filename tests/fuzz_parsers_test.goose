// Fuzz test for the parsers that read bytes jgoose does not control: provider streams (SSE, JSON), MCP SSE bodies,
// session files, terminal replies and terminal input. Seeds are valid inputs; each round breaks one in a random way.
// The parsers must not crash, hang or read outside their buffers. scripts/sanitize.sh runs this under ASan and UBSan.
// FUZZ_N sets the number of rounds (default 4000), FUZZ_SEED the start of the random sequence.
// test-stdin: \x1b[A\x1b[1;2B\x1b[99999999999999999999999999~\x1b[<0;1;2M\x1b[<64;99999999999999999999;1M\x1b[<1;2\x1b[<;;;;;;;;;;m\x1b]11;rgb:ffff/ffff/ffff\x07\x1b]11;\x1b[200~paste \x1b[ \x1b[201~\x1bO\x1b[;;;;~\x1b[5\x1b\x1b\x1b[\377\376\x1b]\x1b[200~never closed \x1b[20
import std;
import os;
import json;
import src.types;
import src.sys;
import src.provider;
import src.mcp_rpc;
import src.session;
import src.theme;
import src.tui_view;
import src.ui;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }

var seed: i64 = 20261223;
fn rnd(n: i64) -> i64 {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    return if n <= 0 { 0 } else { (seed >> 8) % n };
}

// One random change: cut, flip, insert, repeat a part, or nest deeply.
fn mutate(NASTY: const u8[:][:], src: const u8[:], out: u8[>..]&) {
    out.clear();
    let k = rnd(8);
    if k == 0 { out.append(src[0..rnd(src.len + 1)]); return; }
    if k == 1 { out.append(src[rnd(src.len + 1)..]); return; }
    let at = rnd(src.len + 1);
    out.append(src[0..at]);
    if k == 2 { out.push(rnd(256) as u8); if at < src.len { out.append(src[at + 1..]); } return; }
    if k == 3 { var n = 1 + rnd(4); while n > 0 { out.push(rnd(256) as u8); n--; } }
    if k == 4 || k == 5 { out.append(NASTY[rnd(NASTY.len)]); }
    if k == 6 { let a = rnd(src.len + 1); let b = a + rnd(src.len - a + 1); var n = 1 + rnd(30); while n > 0 { out.append(src[a..b]); n--; } }
    if k == 7 { let open: u8 = if rnd(2) == 0 { '[' } else { '{' }; var n = 1 + rnd(3000); while n > 0 { out.push(open); if open == '{' { out.append("\"a\":"); } n--; } }
    out.append(src[at..]);
}

let MCP_BODY: const u8[:] = "event: message\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\n\nevent: message\r\ndata: {\"jsonrpc\":\"2.0\",\"id\":7,\r\ndata: \"result\":{\"content\":[{\"type\":\"text\",\"text\":\"ok\"}]}}\n\n: comment\ndata:{\"id\":8}\n";

fn newp() -> provider::Parser { return provider::Parser { kind: -1, index: -1, in_tok: 0, out_tok: 0, failed: false, cost: 0.0, has_cost: false }; }

// A whole stream: the seed events in order, some of them broken, some left out, some twice.
fn fuzz_stream(NASTY: const u8[:][:], anthropic: bool, events: const u8[:][:]) {
    var p = newp();
    var id:     u8[>..]        = []; var name: u8[>..] = []; var text: u8[>..] = []; var perr: u8[>..] = [];
    var blocks: jc::Block[>..] = [];
    // the whole stream is put together first: the parser may not be handed text that the caller still holds
    var all: u8[>..] = []; var ends: i64[>..] = [];
    var m:   u8[>..] = [];
    var i:   i64     = 0;
    while i < events.len {
        let how = rnd(10);
        if how < 5 { all.append(events[i]); ends.push(all.len); }
        else if how < 9 { mutate(NASTY, events[i], m); all.append(m); ends.push(all.len); }
        if how == 9 && rnd(2) == 0 && i > 0 { i--; }   // again
        if rnd(12) == 0 { mutate(NASTY, events[rnd(events.len)], m); all.append(m); ends.push(all.len); }
        i++;
    }
    var from: i64 = 0;
    for e in ends { provider::sse_dispatch(anthropic, all[from..e], p, id, name, text, blocks, perr); from = e; }
    provider::flush(p, id, name, text, blocks);
    for b in blocks { blocks_seen++; bytes_seen += b.text.len + b.id.len + b.name.len; }
}
var blocks_seen: i64 = 0; var bytes_seen: i64 = 0;

fn env_num(name: const u8[:], dflt: i64) -> i64 {
    var v: u8[>..] = [];
    guard ::env(name, v) && v.len > 0 else { return dflt; }
    var n: i64 = 0;
    for c in v { if c >= '0' && c <= '9' && n < 100000000 { n = n * 10 + (c - '0'); } }
    return n;
}

fn main() {
    let NASTY = ["\"", "\\", "{", "}", "[", "]", ",", ":", "\\u", "\\ud800", "\x00", "\xff\xfe", "\xc3", "\xf0\x9f", "1e999999", "-", "99999999999999999999999999999",
        "null", "true", "\n", "\r\n", "data: ", "\n\n", "[DONE]", "\"index\":-1", "\"index\":99999999999", "\"arguments\":", "\"input_tokens\":-9223372036854775808"];
    let SSE_OPENAI = [
        "{\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"Hello \\u00e9 \\ud83d\\ude00\"}}]}",
        "{\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"bash\",\"arguments\":\"{\\\"command\\\":\"}}]}}]}",
        "{\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":1,\"function\":{\"arguments\":\"\\\"ls\\\"}\"}}]}}]}",
        "{\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"tool_calls\"}],\"usage\":{\"prompt_tokens\":12,\"completion_tokens\":3,\"cost\":0.25,\"prompt_tokens_details\":{\"cached_tokens\":4}}}",
        "{\"error\":{\"code\":502,\"message\":\"Upstream said no\",\"type\":\"overloaded_error\"}}",
        "[DONE]"];
    let SSE_ANTHROPIC = [
        "{\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":10,\"cache_read_input_tokens\":2,\"cache_creation_input_tokens\":1}}}",
        "{\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}",
        "{\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Hi\"}}",
        "{\"type\":\"content_block_stop\",\"index\":0}",
        "{\"type\":\"content_block_start\",\"index\":1,\"content_block\":{\"type\":\"tool_use\",\"id\":\"toolu_1\",\"name\":\"read\",\"input\":{}}}",
        "{\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"file_path\\\":\\\"a\\\"}\"}}",
        "{\"type\":\"content_block_start\",\"index\":2,\"content_block\":{\"type\":\"thinking\",\"thinking\":\"\",\"signature\":\"s\"}}",
        "{\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"max_tokens\"},\"usage\":{\"output_tokens\":5}}",
        "{\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}",
        "{\"type\":\"message_stop\"}"];
    let SESSIONS = [
        "{\"format\":2,\"messages\":[{\"role\":0,\"blocks\":[{\"kind\":0,\"text\":\"hi \\u00e9\"}]},{\"role\":1,\"blocks\":[{\"kind\":1,\"id\":\"c1\",\"name\":\"bash\",\"text\":\"{\\\"command\\\":\\\"ls\\\"}\"},{\"kind\":2,\"id\":\"c1\",\"is_error\":true,\"text\":\"no\"}]}]}\n",
        "[{\"role\":0,\"blocks\":[{\"kind\":0,\"text\":\"old format\"}]}]",
        "{\"format\":3,\"messages\":[]}", "{\"messages\":[],\"format\":2}", "{\"format\":2}", "[]", ""];
    let TERM_REPLIES = ["]11;rgb:ffff/ffff/ffff", "11;rgb:0000/0000/0000", "11;rgb:1e1e/1e1e/2e2e", "11;rgba:ff/ff/ff/ff", "11;#ffffff", "11;rgb:/", ""];
    ui::headless = true;   // the text of the broken streams is not shown
    let rounds = env_num("FUZZ_N", 4000);
    seed = env_num("FUZZ_SEED", seed);
    var m: u8[>..] = [];

    var i: i64 = 0;
    while i < rounds { fuzz_stream(NASTY, false, SSE_OPENAI); fuzz_stream(NASTY, true, SSE_ANTHROPIC); i++; }
    check(blocks_seen > 0, str("provider streams: ", rounds, " broken OpenAI and Anthropic streams parsed, ", blocks_seen, " blocks came out"));

    var picked: i64 = 0;
    i = 0;
    while i < rounds {
        mutate(NASTY, MCP_BODY, m);
        var o: u8[>..] = [];
        if mcprpc::sse_pick(m, rnd(3) * 7 - 7, o) { picked++; }
        i++;
    }
    var o7: u8[>..] = [];
    check(mcprpc::sse_pick(MCP_BODY, 7, o7) && find(o7, "\"result\"") >= 0 && picked > 0, str("MCP SSE bodies: ", rounds, " broken bodies read, ", picked, " still had an answer"));

    var good: i64 = 0; var silent: i64 = 0; var unstable: i64 = 0;
    i = 0;
    while i < rounds {
        mutate(NASTY, SESSIONS[rnd(SESSIONS.len)], m);
        var h: jc::Msg[>..] = []; var e: u8[>..] = [];
        if session::decode(m, h, e) {
            good++;
            // what was read can be written and read again, to the same history
            var enc: u8[>..]      = []; session::encode(h, enc);
            var h2:  jc::Msg[>..] = []; var e2: u8[>..] = []; var enc2: u8[>..] = [];
            if !session::decode(enc, h2, e2) { unstable++; } else { session::encode(h2, enc2); if enc != enc2 { unstable++; } }
        } else if e.len == 0 { silent++; }
        i++;
    }
    check(good > 0 && good < rounds, str("session files: ", rounds, " broken files read, ", good, " accepted"));
    check(silent == 0, str("a session file that is refused always says why (", silent, " did not)"));
    check(unstable == 0, str("an accepted session file is written back the same (", unstable, " were not)"));

    i = 0;
    var odd: i64 = 0;
    while i < rounds {
        mutate(NASTY, TERM_REPLIES[rnd(TERM_REPLIES.len)], m);
        let bg = theme::background(m);
        if bg < -1 || bg > 1 { odd++; }
        i++;
    }
    check(odd == 0, str("terminal colour replies: ", rounds, " broken replies read"));

    // terminal input comes from stdin (see the test-stdin line): every sequence ends in a key or in nothing, then EOF
    theme::chosen = true;
    var keys: i64 = 0; var eof = false;
    while keys < 100000 && !eof { let k = tv::read_key(0); if k == tv::KEY_EOF { eof = true; } keys++; }
    check(eof && keys > 10, str("terminal input: broken escape sequences decoded to ", keys, " keys, then the end"));

    if fails > 0 { print(fails, " FAILED"); exit(1); }
    print("ALL PASS");
}
