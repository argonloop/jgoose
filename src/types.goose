// Shared data model. Every module speaks these types; change only with the coordinator.
namespace jc;

// True when url's host is `host` or a subdomain of it. The host is what sits between the scheme (and any user@) and the
// first ':', '/', '?' or '#', compared without case; the name showing up elsewhere in the URL does not count.
fn host_is(url: const u8[:], host: const u8[:]) -> bool {
    var a = find(url, "://");
    a = if a >= 0 { a + 3 } else { 0 };
    var e = a;
    while e < url.len && url[e] != '/' && url[e] != '?' && url[e] != '#' { e++; }
    var i = a;
    while i < e { if url[i] == '@' { a = i + 1; } i++; }   // user:password@host
    i = a;
    while i < e && url[i] != ':' { i++; }
    e = i;
    guard host.len > 0 && e - a >= host.len else { return false; }
    let off = e - host.len;
    guard off == a || url[off - 1] == '.' else { return false; }
    for j in 0..host.len {
        var c = url[off + j];
        if c >= 'A' && c <= 'Z' { c = c + 32; }
        guard c == host[j] else { return false; }
    }
    return true;
}

let VERSION: const u8[:] = "0.11.0";   // the one version string (banner, --version, /version)

// Block kinds.
let TEXT:        u8 = 0;  // text: the text
let TOOL_USE:    u8 = 1;  // id, name, text = tool input as a JSON object string
let TOOL_RESULT: u8 = 2;  // id = tool_use id it answers, text = output, is_error
let THINKING:    u8 = 3;  // text: reasoning (shown, not resent)
let IMAGE:       u8 = 4;  // user image: name = media type (image/png|jpeg|gif|webp), text = base64 data, id = source path

// Permission modes (Shift+Tab cycles in the TUI).
let MODE_NORMAL:    u8 = 0;  // ask before bash/write/edit unless allowed for the session
let MODE_AUTO_EDIT: u8 = 1;  // file edits auto-approved, bash still asks
let MODE_PLAN:      u8 = 2;  // read-only: write/edit/bash refused, model is told to plan

// Roles.
let USER:      u8 = 0;
let ASSISTANT: u8 = 1;

struct Block { kind: u8, is_error: bool, id: u8[varint], name: u8[varint], text: u8[varint] }
struct Msg { role: u8, blocks: Block[varint] }

// input/output_tokens: session totals. last_input_tokens: prompt size of the latest request (exact context use).
// cost_usd: session cost from the model's per-token prices (pricing module).
struct Usage { input_tokens: i64, output_tokens: i64, last_input_tokens: i64 = 0, cost_usd: f64 = 0.0 }

// Fixed-size (inline-capacity strings) so it is mutable: cfg.model.clear(); cfg.model.append(x);
struct Config {
    provider:       u8[..32], // "anthropic" | "openai" (any OpenAI-compatible chat/completions)
    model:          u8[..128],
    api_key:        u8[..512],
    base_url:       u8[..256], // e.g. https://api.anthropic.com or https://api.openai.com/v1
    max_tokens:     i64,
    cwd:            u8[..1024], // working directory tools run in
    home:           u8[..1024], // ~/.jgoose
    session_id:     u8[..64],
    auto_approve:   bool,   // run bash without asking
    mode:           u8,     // MODE_NORMAL | MODE_AUTO_EDIT | MODE_PLAN (Shift+Tab cycles)
    fallback_model: u8[..128] = "",    // used once a request still fails after retries ("id" or "id@provider")
    headless:       bool      = false, // -p mode: no TUI, no interactive prompts
    verbose:        bool,
}
