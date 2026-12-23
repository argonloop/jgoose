import std;
import src.types;
import src.oauth_claude;
import src.provider;
import src.claude_stream;
import src.ui;
fn main() {
    assert(oclaude::auth_status("{\"loggedIn\":true,\"authMethod\":\"claude.ai\",\"email\":\"private\"}") == "signed in");
    assert(oclaude::auth_status("{\"loggedIn\":true,\"authMethod\":\"api_key\"}") != "signed in");
    assert(oclaude::auth_status("{\"loggedIn\":false}") == "signed out");
    assert(oclaude::auth_status("bad") != "signed in");
    var plain: u8[>..] = []; oclaude::no_mentions("{\"a\":\"see @/x and b@c\"}", plain);
    assert(plain == "{\"a\":\"see \\u0040/x and b\\u0040c\"}");
    var hist: jc::Msg[>..] = [];
    var usage = jc::Usage { 0, 0 };
    var err: u8[>..] = [];
    let req = "{\"structured_output\":{\"text\":\"\",\"tool\":\"read\",\"arguments\":\"{}\"},\"usage\":{\"input_tokens\":10,\"output_tokens\":2}}";
    assert(!provider::claude_reply(req, "[]", hist, usage, err));
    assert(!provider::claude_reply("{\"is_error\":true,\"result\":\"private\"}", "[]", hist, usage, err));
    assert(hist.len == 0 && usage.input_tokens == 0 && find(err, "private") < 0);
    err.clear();
    assert(provider::claude_reply(req, "[{\"name\":\"read\"}]", hist, usage, err));
    assert(hist.len == 1 && usage.input_tokens == 10 && usage.output_tokens == 2);
    for m in hist { for b in m.blocks { assert(b.kind == jc::TOOL_USE && b.name == "read" && b.text == "{}"); } }
    // cached prompt tokens count as input
    let one = "{\"structured_output\":{\"text\":\"\",\"tool\":\"read\",\"arguments\":\"{}\"},\"usage\":{\"input_tokens\":2,\"cache_read_input_tokens\":2382,\"cache_creation_input_tokens\":14801,\"output_tokens\":95}}";
    var h2: jc::Msg[>..] = [];
    var u2 = jc::Usage { 0, 0 };
    assert(provider::claude_reply(one, "[{\"name\":\"read\"}]", h2, u2, err));
    assert(u2.input_tokens == 17185 && u2.last_input_tokens == 17185 && u2.output_tokens == 95);
    // several requests in one CLI run: the session total is the sum, the context size is the last message request
    let many = "{\"structured_output\":{\"text\":\"\",\"tool\":\"read\",\"arguments\":\"{}\"},\"usage\":{\"input_tokens\":5,\"cache_read_input_tokens\":300,\"cache_creation_input_tokens\":30,\"output_tokens\":5,\"iterations\":[{\"type\":\"message\",\"input_tokens\":2,\"cache_read_input_tokens\":100,\"cache_creation_input_tokens\":20},{\"type\":\"message\",\"input_tokens\":3,\"cache_read_input_tokens\":200,\"cache_creation_input_tokens\":10},{\"type\":\"other\",\"input_tokens\":999}]}}";
    assert(provider::claude_reply(many, "[{\"name\":\"read\"}]", h2, u2, err));
    assert(u2.input_tokens == 17185 + 335 && u2.last_input_tokens == 213 && u2.output_tokens == 100);
    // stream-json without a schema: plain text pieces, read one byte at a time
    ui::headless = true;
    let ev = "{\"type\":\"stream_event\",\"event\":{\"type\":\"content_block_start\",\"content_block\":{\"type\":\"text\"}}}\n{\"type\":\"stream_event\",\"event\":{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"one \\\"two\"}}}\n{\"type\":\"result\"}";
    cstream::begin(false);
    var buf: u8[>..] = [];
    for c in ev { buf.push(c); cstream::feed(buf, false); }
    assert(cstream::shown == "one \"two" && cstream::closing.len == 0);
    cstream::feed(buf, true);
    assert(buf.len == 0 && cstream::closing == "{\"type\":\"result\"}");
    print("ALL PASS");
}
