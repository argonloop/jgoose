// LLM providers. OWNER: providers lane. Keep signatures stable.
namespace provider;
import std;
import json;
import src.types;
import src.dbglog;
import src.sys;
import src.oauth;
import src.oauth_claude;
import src.claude_stream;
import src.ui;
import src.pricing;
import src.config;
import src.router;
import src.effort;

// Appends the header lines that authenticate a request to cfg.provider. A local model without a key gets none.
fn auth_headers(cfg: const jc::Config&, out: u8[>..]&) {
    if cfg.provider == "anthropic" { format(out, "x-api-key: ", cfg.api_key, "\nanthropic-version: 2023-06-01\n"); }
    else if cfg.api_key.len > 0 { format(out, "Authorization: Bearer ", cfg.api_key, "\n"); }
}

// Sends system + history + tools to cfg.provider, streams text via ui::stream_text,
// and pushes exactly one ASSISTANT jc::Msg (text + tool_use blocks) onto history.
// tools_json: the Anthropic-style tool array from tools::schema_json.
// Returns false with err filled on failure (history untouched).
fn complete_once(cfg: const jc::Config&, system: const u8[:], tools_json: const u8[:], history: jc::Msg[>..]&, usage: jc::Usage&, err: u8[>..]&) -> bool {
    if cfg.provider == "claude" { return claude_turn(cfg, system, tools_json, history, usage, err); }
    let anthropic = cfg.provider == "anthropic";
    var url:  u8[>..] = [];
    var base: u8[>..] = [];
    base.append(cfg.base_url);
    if base.len == 0 { base.append(if anthropic { "https://api.anthropic.com" } else { "https://api.openai.com/v1" }); }
    while base.len > 0 && base[base.len - 1] == '/' { base.pop(); }
    url.append(base);
    var headers: u8[>..] = [];
    headers.append("Content-Type: application/json\nAccept: text/event-stream\n");
    if oauth::supported(cfg.provider) { guard oauth::authorize(cfg.provider, cfg.base_url, headers, err) else { return false; } }
    else { auth_headers(cfg, headers); }
    var body: u8[>..] = [];
    if anthropic {
        url.append("/v1/messages");
        anthropic_body(cfg, system, tools_json, history, body, caches(tools_json));
    } else {
        url.append("/chat/completions");
        var terr: u8[>..] = [];
        guard openai_body(cfg, system, tools_json, history, body, terr) else { err.append(terr); return false; }
    }
    if cfg.verbose { ui::info(str("[provider] POST ", url, " (", body.len, " bytes)")); }

    let t0 = ::time();
    if dbglog::on() { var cu: u8[>..] = []; dbglog::clean_url(url, cu); dbglog::line(str("POST ", cu, " model ", cfg.model, ", ", body.len, " bytes sent")); }
    let h = sys::stream_open(url, headers, body);
    guard h >= 0 else { err.append("provider: no free stream slot"); return false; }

    var p = Parser { kind: -1, index: -1, in_tok: 0, out_tok: 0, failed: false, cost: 0.0, has_cost: false };
    var cur_id:   u8[>..]        = [];
    var cur_name: u8[>..]        = [];
    var cur_text: u8[>..]        = [];
    var blocks:   jc::Block[>..] = [];
    var perr:     u8[>..]        = [];
    var pending:  u8[>..]        = [];
    var raw:      u8[>..]        = []; // whole body, kept for error reporting
    var ev:       u8[>..]        = []; // data of the SSE event being accumulated
    var has_data = false;
    var rc: i32 = 1;
    while rc == 1 {
        var chunk: u8[>..] = [];
        rc = sys::stream_poll(h, ui::wait_ms(50), chunk);
        if ui::poll_cancel() { stopped = true; sys::stream_close(h); if p.in_tok + p.out_tok > 0 { add_usage(cfg, p, usage); } err.append("cancelled"); return false; }
        guard rc >= 0 else { sys::stream_close(h); dbglog::line(str("  -> no answer (connection or TLS error) after ", ((::time() - t0) * 1000.0) as i64, " ms")); format(err, "provider: transport error: ", chunk); return false; }
        let status = sys::stream_status(h);
        if raw.len < 65536 { raw.append(chunk); }
        if status >= 300 { continue; }
        pending.append(chunk);
        // Process every complete line.
        var start: i64 = 0;
        var i:     i64 = 0;
        while i < pending.len {
            if pending[i] == '\n' {
                var line = pending[start..i];
                if line.len > 0 && line[line.len - 1] == '\r' { line = line[..line.len - 1]; }
                if starts_with(line, "data:") {
                    // SSE: strip one optional leading space; multiple data lines join with '\n'.
                    var d = line[5..];
                    if d.len > 0 && d[0] == ' ' { d = d[1..]; }
                    if has_data { ev.push('\n'); }
                    ev.append(d); has_data = true;
                } else if line.len == 0 && has_data {
                    sse_dispatch(anthropic, ev, p, cur_id, cur_name, cur_text, blocks, perr);
                    ev.clear(); has_data = false;
                }
                start = i + 1;
            }
            i++;
        }
        if start > 0 {
            var rest: u8[>..] = [];
            rest.append(pending[start..]);
            pending.clear();
            pending.append(rest);
        }
    }
    if has_data { sse_dispatch(anthropic, ev, p, cur_id, cur_name, cur_text, blocks, perr); }
    let status = sys::stream_status(h);
    retry_after = sys::stream_retry_after(h);
    sys::stream_close(h);
    dbglog::line(str("  -> HTTP ", status, " after ", ((::time() - t0) * 1000.0) as i64, " ms, ", raw.len, " bytes read"));
    if status == 401 && oauth::supported(cfg.provider) { format(err, "provider: HTTP 401; use /login ", cfg.provider); return false; }
    guard status >= 200 && status < 300 else { format(err, "provider: HTTP ", status, ": "); short_error(raw, err); return false; }
    guard !p.failed else { if p.in_tok + p.out_tok > 0 { add_usage(cfg, p, usage); } format(err, if stream_error_retryable(perr) { "provider: stream error (temporary): " } else { "provider: stream error: " }, perr); return false; }
    // A connection that closes early looks like a normal end of the body. Without an end marker (finish_reason, [DONE],
    // message_stop) the reply is not complete: nothing of it is kept and none of its tool calls run.
    if !p.ended {
        if p.in_tok + p.out_tok > 0 { add_usage(cfg, p, usage); }
        err.append("provider: transport error: the reply ended before it was complete");
        return false;
    }
    flush(p, cur_id, cur_name, cur_text, blocks);
    add_usage(cfg, p, usage);
    if !ui::flow_out() { stopped = true; err.append("cancelled"); return false; }   // the end of the text is still appearing
    history.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(blocks) });
    cut = p.cut;
    return true;
}

fn add_usage(cfg: const jc::Config&, p: const Parser&, usage: jc::Usage&) {
    usage.input_tokens += p.in_tok;
    usage.output_tokens += p.out_tok;
    usage.last_input_tokens = p.in_tok;
    // OpenRouter's exact usage.cost when present, else catalog prices.
    // Local models are free whatever the server reports.
    usage.cost_usd += if config::provider_label(cfg) == "local" { 0.0 } else if p.has_cost { p.cost } else { pricing::cost(cfg, p.in_tok, p.out_tok, p.cache_read, p.cache_write) };
}

fn sse_dispatch(anthropic: bool, data: const u8[:], p: Parser&, id: u8[>..]&, name: u8[>..]&, text: u8[>..]&, blocks: jc::Block[>..]&, perr: u8[>..]&) {
    if trim(data) == "[DONE]" { p.ended = true; }
    guard data.len > 0 && trim(data) != "[DONE]" else { return; }
    if anthropic { anthropic_event(data, p, id, name, text, blocks, perr); }
    else { openai_event(data, p, id, name, text, blocks, perr); }
}

struct Parser { kind: i64, index: i64, in_tok: i64, out_tok: i64, failed: bool, cost: f64, has_cost: bool, cut: bool = false, cache_read: i64 = 0, cache_write: i64 = 0, ended: bool = false }   // cut: the reply hit the output token limit. ended: the stream said it was finished

// Finishes the block being accumulated, if any.
fn flush(p: Parser&, id: u8[>..]&, name: u8[>..]&, text: u8[>..]&, blocks: jc::Block[>..]&) {
    if p.kind == jc::TOOL_USE && text.len == 0 { text.append("{}"); }
    if p.kind >= 0 && (p.kind == jc::TOOL_USE || text.len > 0) {
        blocks.push(jc::Block { kind: p.kind as u8, is_error: false, id: copy(id), name: copy(name), text: copy(text) });
    }
    p.kind = -1;
    id.clear(); name.clear(); text.clear();
}

fn begin(p: Parser&, kind: u8, id: u8[>..]&, name: u8[>..]&, text: u8[>..]&, blocks: jc::Block[>..]&) {
    if p.kind != kind || kind == jc::TOOL_USE { flush(p, id, name, text, blocks); }
    p.kind = kind;
}

// ---------- Anthropic ----------

// Prompt caching pays off when the next request starts the same, which only the turn loop's requests (with tools) do.
fn caches(tools_json: const u8[:]) -> bool {
    var e: u8[>..] = [];
    if ::env("JGOOSE_PROMPT_CACHE", e) && (e == "0" || e == "off") { return false; }
    return trim(tools_json).len > 2;
}
let CACHE_MARK = "\"cache_control\":{\"type\":\"ephemeral\"}";

// Number of blocks of a message that go into the request.
fn sent_blocks(m: const jc::Msg&) -> i64 {
    var n: i64 = 0;
    for b in m.blocks { if b.kind == jc::TOOL_USE || b.kind == jc::TOOL_RESULT || (b.kind == jc::IMAGE && m.role == jc::USER) || (b.kind == jc::TEXT && b.text.len > 0) { n++; } }
    return n;
}

// cache: marks what the provider should cache: tools + system, and the conversation up to each of the last two user
// messages (the older mark finds what the previous request wrote). The Claude CLI gets the same body as text, without marks.
fn anthropic_body(cfg: const jc::Config&, system: const u8[:], tools_json: const u8[:], history: jc::Msg[>..]&, out: u8[>..]&, cache: bool = false) {
    out.push('{');
    json::format_key(out, "model"); json::format_string(out, cfg.model);
    out.push(','); json::format_key(out, "max_tokens"); json::format_int(out, out_limit(cfg));
    out.append(",\"stream\":true");
    if system.len > 0 {
        out.push(','); json::format_key(out, "system");
        if cache { out.append("[{\"type\":\"text\",\"text\":"); json::format_string(out, system); out.push(','); out.append(CACHE_MARK); out.append("}]"); }
        else { json::format_string(out, system); }
    }
    if trim(tools_json).len > 2 { out.append(",\"tools\":"); out.append(tools_json); }
    out.append(",\"messages\":[");
    var first_msg = true;
    var users: i64 = 0;   // user messages still to come
    if cache { for m in history { if m.role == jc::USER && sent_blocks(m) > 0 { users++; } } }
    for m in history {
        let n = sent_blocks(m);
        guard n > 0;
        let mark = cache && m.role == jc::USER && users <= 2;
        if m.role == jc::USER { users--; }
        if !first_msg { out.push(','); }
        first_msg = false;
        out.append("{\"role\":");
        json::format_string(out, if m.role == jc::ASSISTANT { "assistant" } else { "user" });
        out.append(",\"content\":[");
        var first = true;
        for b in m.blocks {
            if b.kind == jc::TEXT && b.text.len > 0 {
                if !first { out.push(','); } first = false;
                out.append("{\"type\":\"text\",\"text\":"); json::format_string(out, b.text); out.push('}');
            } else if b.kind == jc::IMAGE && m.role == jc::USER {
                if !first { out.push(','); } first = false;
                out.append("{\"type\":\"image\",\"source\":{\"type\":\"base64\",\"media_type\":"); json::format_string(out, b.name);
                out.append(",\"data\":"); json::format_string(out, b.text); out.append("}}");
            } else if b.kind == jc::TOOL_USE {
                if !first { out.push(','); } first = false;
                out.append("{\"type\":\"tool_use\",\"id\":"); json::format_string(out, b.id);
                out.append(",\"name\":"); json::format_string(out, b.name);
                out.append(",\"input\":"); out.append(if valid_object(b.text) { b.text[..] } else { "{}" }); out.push('}');
            } else if b.kind == jc::TOOL_RESULT {
                if !first { out.push(','); } first = false;
                out.append("{\"type\":\"tool_result\",\"tool_use_id\":"); json::format_string(out, b.id);
                out.append(",\"content\":"); json::format_string(out, if b.text.len > 0 { b.text[..] } else { "(no output)" });
                if b.is_error { out.append(",\"is_error\":true"); }
                out.push('}');
            }
        }
        if mark { out.resize(out.len - 1, 0); out.push(','); out.append(CACHE_MARK); out.push('}'); }   // on its last block
        out.append("]}");
    }
    out.append("]}");
}

fn valid_object(s: const u8[:]) -> bool {
    var doc: json::Node[>..] = [];
    var dec: u8[>..]         = [];
    let root, e = json::parse(s, doc, dec);
    guard root else { return false; }
    return trim(s).len > 0 && trim(s)[0] == '{';
}

fn anthropic_event(data: const u8[:], p: Parser&, id: u8[>..]&, name: u8[>..]&, text: u8[>..]&, blocks: jc::Block[>..]&, perr: u8[>..]&) {
    var doc: json::Node[>..] = [];
    var dec: u8[>..]         = [];
    let root, e = json::parse(data, doc, dec);
    guard root else { return; }
    let t, _ = json::as_string(json::member(root, "type"));
    if t == "message_start" {
        let u = json::member(json::member(root, "message"), "usage");
        let a, _ = json::as_i64(json::member(u, "input_tokens"));
        let c, _ = json::as_i64(json::member(u, "cache_read_input_tokens"));
        let w, _ = json::as_i64(json::member(u, "cache_creation_input_tokens"));
        p.in_tok += a + c + w; p.cache_read += c; p.cache_write += w;
    } else if t == "content_block_start" {
        let cb = json::member(root, "content_block");
        let ct, _ = json::as_string(json::member(cb, "type"));
        if ct == "tool_use" {
            begin(p, jc::TOOL_USE, id, name, text, blocks);
            let i, _ = json::as_string(json::member(cb, "id"));
            let nm, _ = json::as_string(json::member(cb, "name"));
            id.append(i); name.append(nm);
        } else if ct == "thinking" {
            begin(p, jc::THINKING, id, name, text, blocks);
        } else if ct == "text" {
            begin(p, jc::TEXT, id, name, text, blocks);
        } else {
            flush(p, id, name, text, blocks);
        }
    } else if t == "content_block_delta" {
        let d = json::member(root, "delta");
        let dt, _ = json::as_string(json::member(d, "type"));
        if dt == "text_delta" {
            if p.kind != jc::TEXT { begin(p, jc::TEXT, id, name, text, blocks); }
            let s, _ = json::as_string(json::member(d, "text"));
            text.append(s); ui::stream_text(s);
        } else if dt == "input_json_delta" {
            let s, _ = json::as_string(json::member(d, "partial_json"));
            text.append(s);
        } else if dt == "thinking_delta" {
            let s, _ = json::as_string(json::member(d, "thinking"));
            text.append(s); ui::stream_thinking(s);
        }
    } else if t == "content_block_stop" {
        flush(p, id, name, text, blocks);
    } else if t == "message_delta" {
        let o, _ = json::as_i64(json::member(json::member(root, "usage"), "output_tokens"));
        p.out_tok += o;
        let sr, _ = json::as_string(json::member(json::member(root, "delta"), "stop_reason"));
        if sr == "max_tokens" { p.cut = true; }
        if sr.len > 0 { p.ended = true; }
    } else if t == "message_stop" {
        p.ended = true;
    } else if t == "error" {
        p.failed = true;
        perr.append(data);
    }
}

// ---------- OpenAI-compatible ----------

fn openai_body(cfg: const jc::Config&, system: const u8[:], tools_json: const u8[:], history: jc::Msg[>..]&, out: u8[>..]&, err: u8[>..]&) -> bool {
    out.push('{');
    json::format_key(out, "model"); json::format_string(out, cfg.model);
    if cfg.max_tokens > 0 || raised > 0 {
        // api.openai.com rejects max_tokens for newer models (gpt-5+, o-series); OpenRouter etc. take max_tokens.
        out.push(','); json::format_key(out, if effort::openai_host(cfg) { "max_completion_tokens" } else { "max_tokens" }); json::format_int(out, out_limit(cfg));
    }
    out.append(",\"stream\":true,\"stream_options\":{\"include_usage\":true}");
    if effort::openrouter(cfg) {
        out.append(",\"usage\":{\"include\":true}");
        // Claude models cache only on request; the others do it by themselves.
        if (starts_with(cfg.model, "anthropic/") || starts_with(cfg.model, "~anthropic/")) && caches(tools_json) { out.push(','); out.append(CACHE_MARK); }
    }
    effort::openai(cfg, out);
    if trim(tools_json).len > 2 {
        out.append(",\"tools\":");
        guard openai_tools(tools_json, out, err) else { return false; }
    }
    out.append(",\"messages\":[");
    var first_msg = true;
    if system.len > 0 {
        out.append("{\"role\":\"system\",\"content\":"); json::format_string(out, system); out.push('}');
        first_msg = false;
    }
    for m in history {
        if m.role == jc::ASSISTANT {
            var txt: u8[>..] = [];
            var ncalls = 0;
            for b in m.blocks { if b.kind == jc::TEXT { txt.append(b.text); } else if b.kind == jc::TOOL_USE { ncalls++; } }
            guard txt.len > 0 || ncalls > 0;
            if !first_msg { out.push(','); } first_msg = false;
            out.append("{\"role\":\"assistant\",\"content\":");
            if txt.len > 0 { json::format_string(out, txt); } else { out.append("null"); }
            if ncalls > 0 {
                out.append(",\"tool_calls\":[");
                var first = true;
                for b in m.blocks {
                    guard b.kind == jc::TOOL_USE;
                    if !first { out.push(','); } first = false;
                    out.append("{\"id\":"); json::format_string(out, b.id);
                    out.append(",\"type\":\"function\",\"function\":{\"name\":"); json::format_string(out, b.name);
                    out.append(",\"arguments\":"); json::format_string(out, if valid_object(b.text) { b.text[..] } else { "{}" });   // as the Anthropic path does
                    out.append("}}");
                }
                out.push(']');
            }
            out.push('}');
        } else {
            // tool results become role:tool messages; text becomes one user message after them.
            for b in m.blocks {
                guard b.kind == jc::TOOL_RESULT;
                if !first_msg { out.push(','); } first_msg = false;
                out.append("{\"role\":\"tool\",\"tool_call_id\":"); json::format_string(out, b.id);
                out.append(",\"content\":");
                var c: u8[>..] = [];
                if b.is_error { c.append("Error: "); }
                c.append(b.text);
                if c.len == 0 { c.append("(no output)"); }
                json::format_string(out, c);
                out.push('}');
            }
            var txt: u8[>..] = [];
            var nimg = 0;
            for b in m.blocks { if b.kind == jc::TEXT { txt.append(b.text); } else if b.kind == jc::IMAGE { nimg++; } }
            if nimg > 0 {
                if !first_msg { out.push(','); } first_msg = false;
                out.append("{\"role\":\"user\",\"content\":[");
                var first = true;
                if txt.len > 0 { out.append("{\"type\":\"text\",\"text\":"); json::format_string(out, txt); out.push('}'); first = false; }
                for b in m.blocks {
                    guard b.kind == jc::IMAGE;
                    if !first { out.push(','); } first = false;
                    out.append("{\"type\":\"image_url\",\"image_url\":{\"url\":\"data:");
                    json::format_escaped(out, b.name); out.append(";base64,"); json::format_escaped(out, b.text); out.append("\"}}");
                }
                out.append("]}");
            } else if txt.len > 0 {
                if !first_msg { out.push(','); } first_msg = false;
                out.append("{\"role\":\"user\",\"content\":"); json::format_string(out, txt); out.push('}');
            }
        }
    }
    out.append("]}");
    return true;
}

// Anthropic [{name, description, input_schema}] -> OpenAI [{type:function, function:{name, description, parameters}}].
fn openai_tools(tools_json: const u8[:], out: u8[>..]&, err: u8[>..]&) -> bool {
    var r = json::reader(tools_json);
    var scratch: u8[>..] = [];
    out.push('[');
    var first = true;
    json::each_element(r) {
        if !first { out.push(','); } first = false;
        out.append("{\"type\":\"function\",\"function\":{");
        var fm = true;
        json::each_member(r) { key =>
            if key == "name" || key == "description" {
                if !fm { out.push(','); } fm = false;
                json::format_key(out, key);
                scratch.clear();
                json::format_string(out, json::read_string(r, scratch));
            } else if key == "input_schema" {
                if !fm { out.push(','); } fm = false;
                out.append("\"parameters\":");
                let s = r.pos;
                json::skip(r);
                out.append(r.text[s..r.pos]);
            } else {
                json::skip(r);
            }
        };
        out.append("}}");
    };
    out.push(']');
    guard json::finish(r) else { format(err, "provider: bad tools json: ", json::message(r)); return false; }
    return true;
}

fn openai_event(data: const u8[:], p: Parser&, id: u8[>..]&, name: u8[>..]&, text: u8[>..]&, blocks: jc::Block[>..]&, perr: u8[>..]&) {
    var doc: json::Node[>..] = [];
    var dec: u8[>..]         = [];
    let root, e = json::parse(data, doc, dec);
    guard root else { return; }
    let er = json::member(root, "error");
    if er { p.failed = true; perr.append(data); return; }
    let u = json::member(root, "usage");
    if u {
        let a, _ = json::as_i64(json::member(u, "prompt_tokens"));
        let o, _ = json::as_i64(json::member(u, "completion_tokens"));
        p.in_tok += a; p.out_tok += o;
        let c, has_c = json::as_f64(json::member(u, "cost"));
        if has_c { p.cost += c; p.has_cost = true; }
    }
    let choices = json::member(root, "choices");
    guard choices else { return; }
    let fr, _ = json::as_string(json::member(choices.first, "finish_reason"));
    if fr == "length" { p.cut = true; }
    if fr.len > 0 { p.ended = true; }
    let d = json::member(choices.first, "delta");
    var rs: u8[>..] = [];
    let r1, _ = json::as_string(json::member(d, "reasoning_content")); rs.append(r1);
    if rs.len == 0 { let r2, _ = json::as_string(json::member(d, "reasoning")); rs.append(r2); }
    if rs.len > 0 {
        if p.kind != jc::THINKING { begin(p, jc::THINKING, id, name, text, blocks); }
        text.append(rs); ui::stream_thinking(rs);
    }
    var cs: u8[>..] = [];
    let c, _ = json::as_string(json::member(d, "content")); cs.append(c);
    if cs.len > 0 {
        if p.kind != jc::TEXT { begin(p, jc::TEXT, id, name, text, blocks); }
        text.append(cs); ui::stream_text(cs);
    }
    let tcs = json::member(d, "tool_calls");
    if tcs {
        var k: i64 = 0;
        loop {
            let tc = nth(tcs, k);
            guard tc else { break; }
            k++;
            let idx, has_idx = json::as_i64(json::member(tc, "index"));
            var tidb: u8[>..] = [];
            let tid0, has_id = json::as_string(json::member(tc, "id")); tidb.append(tid0);
            let tid = tidb[..];
            let f = json::member(tc, "function");
            let new_call = p.kind != jc::TOOL_USE || (has_idx && idx != p.index) || (!has_idx && has_id && tid.len > 0 && tid != id);
            if new_call {
                begin(p, jc::TOOL_USE, id, name, text, blocks);
                p.index = if has_idx { idx } else { -1 };
            }
            if has_id && id.len == 0 { id.append(tid); }
            let nm, has_nm = json::as_string(json::member(f, "name"));
            let args, has_args = json::as_string(json::member(f, "arguments"));
            if has_nm { name.append(nm); }
            if has_args { text.append(args); }
        }
    }
}

// The k-th child of an array or object node, or null.
fn nth(n: json::Node?, k: i64) -> json::Node? { return pricing::nth(n, k); }

// Readable error from a JSON error body: OpenRouter's metadata.raw, else error.message, else the body.
fn short_error(raw: const u8[:], out: u8[>..]&) {
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(raw, doc, dec);
    let e = json::member(root, "error");
    let r, has_raw = json::as_string(json::member(json::member(e, "metadata"), "raw"));
    if has_raw && r.len > 0 { out.append(r); return; }
    let m, has_msg = json::as_string(json::member(e, "message"));
    if has_msg && m.len > 0 { out.append(m); return; }
    if raw.len > 500 { out.append(raw[..500]); out.append("…"); } else { out.append(raw); }
}

fn tok_char(c: u8) -> bool { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.'; }
fn lower(c: u8) -> u8 { return if c >= 'A' && c <= 'Z' { c + 32 } else { c }; }
fn starts_ci(s: const u8[:], p: const u8[:]) -> bool {
    guard s.len >= p.len else { return false; }
    var i: i64 = 0;
    while i < p.len { guard lower(s[i]) == p[i] else { return false; } i++; }
    return true;
}

// Copies s to out with secrets masked: sk-... keys, Bearer tokens, and values of
// api_key / apikey / api-key / x-api-key / authorization / token keys (JSON or header style).
fn redact(s: const u8[:], out: u8[>..]&) {
    var i: i64 = 0;
    while i < s.len {
        let prev_tok = i > 0 && tok_char(s[i - 1]);
        if !prev_tok && starts_with(s[i..], "sk-") {
            var e = i + 3; while e < s.len && tok_char(s[e]) { e++; }
            if e - i >= 11 { out.append("sk-***"); i = e; continue; }
        }
        if !prev_tok && starts_ci(s[i..], "bearer ") {
            var e = i + 7; while e < s.len && s[e] == ' ' { e++; }
            let b = e; while e < s.len && tok_char(s[e]) { e++; }
            if e > b { out.append(s[i..i + 7]); out.append("***"); i = e; continue; }
        }
        var matched = false;
        if !prev_tok {
            for k in ["x-api-key", "api_key", "apikey", "api-key", "authorization", "access_token", "token"] {
                guard !matched && starts_ci(s[i..], k);
                var e = i + k.len;
                guard e >= s.len || !tok_char(s[e]);
                if e < s.len && s[e] == '"' { e++; }
                while e < s.len && s[e] == ' ' { e++; }
                guard e < s.len && (s[e] == ':' || s[e] == '='); e++;
                while e < s.len && s[e] == ' ' { e++; }
                var quoted = false;
                if e < s.len && s[e] == '"' { quoted = true; e++; }
                var vs = e;
                if starts_ci(s[vs..], "bearer ") { vs += 7; e = vs; }
                while e < s.len && s[e] != '"' && s[e] != ',' && s[e] != '}' && s[e] != '\n' && (quoted || s[e] != ' ') { e++; }
                guard e > vs;
                out.append(s[i..vs]);
                out.append("***");
                i = e; matched = true;
            }
        }
        if matched { continue; }
        out.push(s[i]); i++;
    }
}

// An error event inside an HTTP 200 stream that is worth another try: providers and routers report an overloaded or
// failing upstream this way once the stream has started. Decided by its code or type, not by its wording.
fn stream_error_retryable(data: const u8[:]) -> bool {
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(data, doc, dec);
    let e = json::member(root, "error");
    guard e else { return false; }
    var code: i64 = 0;
    let n, hn = json::as_i64(json::member(e, "code"));
    if hn { code = n; }
    else { let cs, hs = json::as_string(json::member(e, "code")); if hs { let v, ok = parse_int(cs); if ok { code = v; } } }
    for c in [408, 429, 500, 502, 503, 504, 529] { if code == c { return true; } }
    let t, ht = json::as_string(json::member(e, "type"));
    if ht { for w in ["overloaded_error", "rate_limit_error", "api_error", "server_error", "timeout_error", "service_unavailable"] { if t == w { return true; } } }
    return false;
}

var retry_after: i64 = 0;   // seconds the last response asked to wait (Retry-After), 0 if it did not say
let RETRY_AFTER_MAX: i64 = 60;

fn retryable(err: const u8[:]) -> bool {
    // The post-quantum TLS policy (native/shim.h) fails the same way every time.
    if find(err, "post-quantum TLS is required") >= 0 || find(err, "refusing unencrypted") >= 0 { return false; }
    for code in ["HTTP 429", "HTTP 500", "HTTP 502", "HTTP 503", "HTTP 504", "HTTP 529", "transport error", "stream error (temporary)"] {
        if find(err, code) >= 0 { return true; }
    }
    return false;
}

// ---------- Replies cut off at the output token limit ----------
// Models that think first can spend the whole limit before they answer. max_tokens is where a session starts: a cut-off
// reply raises it (kept for the session) and the request is repeated. Half an answer is kept and continued; half a tool
// call is dropped, never run.

let LIMIT_FIRST: i64 = 32768;
let LIMIT_TOP:   i64 = 65536;
let CUT_TRIES:   i64 = 6;
var raised:    i64     = 0; // limit in use when above cfg.max_tokens; 0 = not raised
var raised_in: u8[>..] = [];   // the session it was raised in
struct Kept { id: u8[..64], n: i64 }
var kept:    Kept[>..] = []; // limits raised in the other sessions of this process, for /resume
var cut:     bool      = false; // the last reply hit the limit
var stopped: bool      = false; // the user cancelled the last complete() (an API error can say "cancelled" too)

fn base_limit(cfg: const jc::Config&) -> i64 { return if cfg.max_tokens > 0 { cfg.max_tokens } else { 8192 }; }
fn out_limit(cfg: const jc::Config&) -> i64 { let b = base_limit(cfg); return if raised > b { raised } else { b }; }

// The API refused the request because of its output limit, not for another reason.
fn limit_refused(e: const u8[:]) -> bool {
    guard find(e, "HTTP 400") >= 0 || find(e, "HTTP 402") >= 0 || find(e, "HTTP 422") >= 0 else { return false; }
    for w in ["max_tokens", "max_completion_tokens", "max_output_tokens", "output tokens", "completion tokens", "context length"] { if find(e, w) >= 0 { return true; } }
    return false;
}

// Puts the limit of the previous session aside and takes up the one id had, if any.
fn enter_session(id: const u8[:]) {
    guard raised_in != id else { return; }
    if raised_in.len > 0 { kept.push(Kept { id: raised_in, n: raised }); }   // 0 too: it may have been lowered since
    raised = 0;
    for k in kept { if k.id == id { raised = k.n; } }   // the latest entry wins
    raised_in.clear(); raised_in.append(id);
}

fn truncate(history: jc::Msg[>..]&, n: i64) {
    var tmp: jc::Msg[>..] = []; var i: i64 = 0;
    for m in history { if i < n { tmp.push(copy(m)); } i++; }
    history.clear();
    for m in tmp { history.push(copy(m)); }
}
fn push_text(history: jc::Msg[>..]&, role: u8, s: const u8[:]) {
    var bs: jc::Block[>..] = [];
    bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: s });
    history.push(jc::Msg { role: role, blocks: copy(bs) });
}

fn complete(cfg: const jc::Config&, system: const u8[:], tools_json: const u8[:], history: jc::Msg[>..]&, usage: jc::Usage&, err: u8[>..]&) -> bool {
    let n0: i64 = history.len;
    var head:    u8[>..] = [];   // text of cut-off replies so far
    var cut_at:  i64     = 0;    // largest limit a reply without text was cut at
    var refused: i64     = 0;    // smallest raised limit the provider refused
    var tries:   i64     = 0;
    stopped = false;
    enter_session(cfg.session_id);
    var rc = copy(cfg);
    route(rc, history);          // once: a request to continue says nothing about how hard the task is
    loop {
        tries++;
        let lim = out_limit(cfg);
        if head.len > 0 {
            push_text(history, jc::ASSISTANT, head);
            push_text(history, jc::USER, "[jgoose] Your reply was cut off at the output token limit. Continue exactly where it stopped, without repeating anything.");
        }
        cut = false;
        var e: u8[>..] = [];
        if !router::budget_ok(usage.cost_usd, e) || !complete_model(rc, system, tools_json, history, usage, e) {
            truncate(history, n0);
            if lim > base_limit(cfg) && limit_refused(e) {   // the provider may not allow the raised limit: step down, at the end to the configured one
                refused = lim;
                raised = if lim / 2 > base_limit(cfg) { lim / 2 } else { 0 };
                if out_limit(cfg) > cut_at && tries < CUT_TRIES { continue; }
                err.append(str("the reply was cut off at the output token limit (", cut_at, ") and the provider refused a higher one: ", e));
            } else { err.append(e); }
            if head.len > 0 { push_text(history, jc::ASSISTANT, head); }
            return false;
        }
        var text: u8[>..] = []; var tool = false; var i: i64 = 0;
        for m in history { i++; guard i == history.len; for b in m.blocks { if b.kind == jc::TEXT { text.append(b.text); } if b.kind == jc::TOOL_USE { tool = true; } } }
        if !cut {
            if head.len > 0 { join(history, n0, head); }
            return true;
        }
        truncate(history, n0);
        let half = !tool && trim(text).len > 0;
        if half { head.append(text); } else { cut_at = lim; }
        var next = if lim < LIMIT_FIRST { LIMIT_FIRST } else { LIMIT_TOP };
        if refused > 0 && next >= refused { next = lim; }
        if next > lim { raised = next; }
        if tries >= CUT_TRIES || (!half && next <= lim) {
            if head.len > 0 { push_text(history, jc::ASSISTANT, head); }
            err.append(str("the reply was cut off at the output token limit (", lim, ") ", tries, " times; try a smaller step or another model"));
            return false;
        }
        if !half { ui::live_retry("the reply was cut off at the output token limit"); }   // asked again from the start
        ui::info(str("the reply was cut off at the output token limit (", lim, "); ", if half { "continuing" } else { "retrying" }, " with ", out_limit(cfg)));
    }
}

// Replaces everything after the first n messages by the last one, with head put before its text.
fn join(history: jc::Msg[>..]&, n: i64, head: const u8[:]) {
    var bs: jc::Block[>..] = []; var i: i64 = 0; var done = false;
    for m in history { i++; guard i == history.len; for b in m.blocks {
        if b.kind == jc::TEXT && !done {
            done = true;
            bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: str(head, b.text) });
        } else {
            if b.kind == jc::TOOL_USE && !done { done = true; bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: head }); }
            bs.push(copy(b));
        }
    } }
    if !done { bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: head }); }
    truncate(history, n);
    history.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(bs) });
}

// complete_once with retries on rate limits, overload and transient network errors
// (4 attempts, 2s/4s/8s backoff; Esc during the wait cancels). If it still fails with a
// retryable error and cfg.fallback_model is set ("id" or "id@provider"), retries once with it.
// complete() refuses to send once the session cost reached router::budget_usd.

// With the router on, swaps cfg.model for the cheap or strong model (announced via ui::info on change).
fn route(cfg: jc::Config&, history: jc::Msg[>..]&) {
    var pick: u8[>..] = [];
    router::choose(cfg.model, config::provider_label(cfg), history, pick);
    if pick.len > 0 && pick.len <= 128 && pick != cfg.model {
        cfg.model.clear(); cfg.model.append(pick);
        announce(pick, "cheap");
    } else if pick.len > 0 { announce(cfg.model, "strong"); }
}

fn announce(model: const u8[:], tier: const u8[:]) {
    guard model != router::last_shown else { return; }
    router::last_shown.clear(); router::last_shown.append(model);
    ui::info(str("router: ", tier, " model ", model));
}

// Set by complete_retry when it gave up because --budget was spent, not because of what the provider answered.
var budget_stop = false;

fn complete_model(cfg: const jc::Config&, system: const u8[:], tools_json: const u8[:], history: jc::Msg[>..]&, usage: jc::Usage&, err: u8[>..]&) -> bool {
    var e: u8[>..] = [];
    if complete_retry(cfg, system, tools_json, history, usage, e) { return true; }
    guard cfg.fallback_model.len > 0 && retryable(e) && !budget_stop else { err.append(e); return false; }
    var fb = copy(cfg);
    let spec = cfg.fallback_model[..];
    let at = find(spec, "@");
    if at >= 0 {
        let prov = spec[at + 1..];
        config::use_provider(fb, if config::is_provider(prov) { prov } else { "anthropic" });
        fb.model.clear(); fb.model.append(spec[..at]);
    } else {
        fb.model.clear(); fb.model.append(spec);
    }
    fb.fallback_model.clear();
    var be: u8[>..] = [];
    guard router::budget_ok(usage.cost_usd, be) else { format(err, e, "; ", be); return false; }
    ui::info(str("↪ ", e, " · falling back to ", fb.model));
    var e2: u8[>..] = [];
    ui::live_retry(str("fallback ", fb.model));
    guard complete_retry(fb, system, tools_json, history, usage, e2) else { format(err, e, "; fallback ", fb.model, ": ", e2); return false; }
    ui::info(str("↪ answered by ", fb.model));
    return true;
}

fn complete_retry(cfg: const jc::Config&, system: const u8[:], tools_json: const u8[:], history: jc::Msg[>..]&, usage: jc::Usage&, err: u8[>..]&) -> bool {
    var attempt = 1;
    budget_stop = false;
    loop {
        var e: u8[>..] = [];
        retry_after = 0;   // of this attempt only: one that fails before any response must not wait for an earlier one
        if complete_once(cfg, system, tools_json, history, usage, e) { return true; }
        var red: u8[>..] = []; redact(e, red); e.clear(); e.append(red);
        guard attempt < 4 && retryable(e) else { err.append(e); return false; }
        // a failed attempt can have cost something: no further one once the budget is spent
        var be: u8[>..] = [];
        guard router::budget_ok(usage.cost_usd, be) else { budget_stop = true; format(err, e, "; ", be); return false; }
        // Exponential, but never sooner than the server asked for (up to a minute), plus up to a second of jitter so
        // that parallel subagents do not all come back in the same instant.
        var wait_s: i64 = 1 << attempt;
        if retry_after > wait_s { wait_s = min(retry_after, RETRY_AFTER_MAX); }
        let jitter_ms = ((::clock() * 1000000.0) as i64) % 1000;
        ui::live_retry(e);   // text of the failed attempt may already have been shown
        ui::retry(str("⟳ Retrying in ", wait_s, "s (attempt ", attempt + 1, "/4, esc to stop) · ", e));
        var waited: i64 = 0;
        while waited < wait_s * 1000 + jitter_ms {
            ::sleep_ms(100); waited += 100;
            if ui::poll_cancel() { stopped = true; err.append("cancelled"); return false; }
        }
        attempt++;
    }
}

// Claude Code performs inference only. Return at most one structured tool request
// to the normal jgoose approval and execution loop. Never put history in argv.
let CLAUDE_SCHEMA = "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"tool\":{\"type\":\"string\"},\"arguments\":{\"type\":\"string\"}},\"required\":[\"text\",\"tool\",\"arguments\"],\"additionalProperties\":false}";
fn offered(tools: const u8[:], name: const u8[:]) -> bool {
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _ = json::parse(tools, doc, dec); guard root else { return false; }
    var c = root.first;
    while c {
        let n, ok = json::as_string(json::member(c, "name"));
        if ok && n == name { return true; }
        c .= c.next;
    }
    return false;
}
// Whole prompt size of a Claude usage object: input_tokens alone leaves out what was read from or written to the cache.
fn prompt_tokens(u: json::Node?) -> i64 {
    let a, _ = json::as_i64(json::member(u, "input_tokens"));
    let c, _ = json::as_i64(json::member(u, "cache_read_input_tokens"));
    let w, _ = json::as_i64(json::member(u, "cache_creation_input_tokens"));
    return a + c + w;
}
// Prompt size of the CLI's last model request. One CLI run can make several, listed in usage.iterations; their sum
// would overstate the context in use. Without that list, the usage totals are used.
fn last_prompt_tokens(u: json::Node?) -> i64 {
    var last = prompt_tokens(u);
    let its = json::member(u, "iterations");
    guard its else { return last; }
    var c = its.first;
    while c {
        let t, _ = json::as_string(json::member(c, "type"));
        let n = prompt_tokens(c);
        if t == "message" && n > 0 { last = n; }
        c .= c.next;
    }
    return last;
}
fn claude_reply(raw: const u8[:], tools: const u8[:], history: jc::Msg[>..]&, usage: jc::Usage&, err: u8[>..]&) -> bool {
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _ = json::parse(raw, doc, dec);
    guard root else { err.append("Invalid Claude CLI response"); return false; }
    let failed, _f = json::as_bool(json::member(root, "is_error"));
    guard !failed else { err.append("Claude CLI request failed; check /auth and /model"); return false; }
    let u = json::member(root, "usage");
    let input = prompt_tokens(u);
    let output, _o = json::as_i64(json::member(u, "output_tokens"));
    let cost, _c = json::as_f64(json::member(root, "total_cost_usd"));
    let obj = json::member(root, "structured_output");
    let text, ok = json::as_string(if obj { json::member(obj, "text") } else { json::member(root, "result") });
    let name, _n = json::as_string(json::member(obj, "tool"));
    let args, _a = json::as_string(json::member(obj, "arguments"));
    guard ok && (text.len > 0 || name.len > 0) else { err.append("Empty Claude CLI response"); return false; }
    var blocks: jc::Block[>..] = [];
    if text.len > 0 { blocks.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: text }); }
    if name.len > 0 {
        guard offered(tools, name) && valid_object(args) else { err.append("Invalid Claude tool request"); return false; }
        blocks.push(jc::Block { kind: jc::TOOL_USE, is_error: false, id: str("cli_", history.len), name: name, text: args });
    }
    usage.input_tokens += input; usage.last_input_tokens = last_prompt_tokens(u); usage.output_tokens += output; usage.cost_usd += cost;
    var full: u8[>..] = []; full.append(text);   // a copy: showing text can redraw the chat window
    cstream::finish(full);   // what was not shown live
    if !ui::flow_out() { stopped = true; err.append("cancelled"); return false; }
    history.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(blocks) });
    return true;
}
fn claude_turn(cfg: const jc::Config&, system: const u8[:], tools: const u8[:], history: jc::Msg[>..]&, usage: jc::Usage&, err: u8[>..]&) -> bool {
    let base = if ends_with(cfg.model, "[1m]") { cfg.model[..cfg.model.len - 4] } else { cfg.model[..] };   // "sonnet[1m]" asks for the 1M window
    for c in base { guard tok_char(c) || c == ':' else { err.append("Invalid Claude model"); return false; } }
    let auth = oclaude::status();
    guard auth == "signed in" else { format(err, "Claude: ", auth, "; use /login claude"); return false; }
    var cmd: u8[>..] = [];
    format(cmd, "-p --output-format stream-json --verbose --include-partial-messages --tools '' --strict-mcp-config --disable-slash-commands --no-session-persistence --model '", cfg.model, "'");
    if trim(tools).len > 2 { format(cmd, " --json-schema '", CLAUDE_SCHEMA, "'"); }
    var prompt: u8[>..] = [];
    prompt.append("Respond as the assistant to the following conversation. Follow its system instructions. For structured output, return text, tool (empty for final answers), and arguments (JSON object encoded as a string). Only request tools listed in the conversation.\n");
    var body: u8[>..] = []; anthropic_body(cfg, system, tools, history, body);
    oclaude::no_mentions(body, prompt);
    var raw: u8[>..] = [];
    cstream::begin(trim(tools).len > 2);
    let rc = oclaude::run(cmd, prompt, 600, raw, true);
    if rc == -2 { stopped = true; err.append("cancelled"); return false; }
    guard rc == 0 else { format(err, "Claude CLI failed (exit ", rc, "); check /auth and /model"); return false; }
    return claude_reply(raw, tools, history, usage, err);
}
