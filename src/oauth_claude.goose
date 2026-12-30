// The unmodified Claude CLI owns browser sign-in, credentials and refresh.
namespace oclaude;
import std;
import os;
import json;
import src.sys;
import src.ui;
import src.tui_view;
import src.claude_stream;

// Don't let API keys intended for @anthropic silently change the billing source.
// The repo is untrusted: --safe-mode still applies the env block of its .claude/settings.json, which could
// send the token and conversation to another host. Load user settings only, and never start inside the repo.
let CLI = "unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ANTHROPIC_BASE_URL CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY; cd / && exec claude --safe-mode --setting-sources user ";

// claude -p attaches the file behind an @path in its prompt, even with every tool off. That would bypass
// jgoose's read gate, so JSON goes out with @ as its \u0040 escape: same value once parsed, never a mention.
fn no_mentions(js: const u8[:], out: u8[>..]&) {
    for c in js { if c == '@' { out.append("\\u0040"); } else { out.push(c); } }
}

// live: the output is stream-json. Text is shown as it arrives, and out gets only the final result line.
fn run(args: const u8[:], input: const u8[:], seconds: i64, out: u8[>..]&, live: bool = false) -> i32 {
    let h = sys::proc_open(str(CLI, args), "", 0);
    guard h >= 0 else { return -1; }
    let sent = sys::proc_write(h, input);
    sys::proc_close_stdin(h);
    let end = ::time() + seconds;
    var rc:    i32 = 1;
    var total: i64 = 0;   // all that was read: in live mode feed() takes the finished lines out of `out`
    while rc == 1 && ::time() < end && total < 16777216 {
        if seconds > 10 && ui::poll_cancel() { sys::proc_close(h); return -2; }
        let had = out.len;
        rc = sys::proc_read(h, ui::wait_ms(100), out);
        total += out.len - had;
        if live { cstream::feed(out, false); }
        ui::tick();
    }
    if live { cstream::feed(out, true); out.clear(); out.append(cstream::closing); }
    let code = sys::proc_exit_code(h);
    sys::proc_close(h);
    if code == 127 { return 127; }
    return if rc == 0 && sent == 0 { code } else { -1 };
}

fn auth_status(data: const u8[:]) -> const u8[:] {
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _ = json::parse(data, doc, dec);
    guard root else { return "Claude CLI status unavailable"; }
    let yes, ok = json::as_bool(json::member(root, "loggedIn"));
    guard ok && yes else { return "signed out"; }
    let method, _m = json::as_string(json::member(root, "authMethod"));
    return if method == "claude.ai" || method == "oauth_token" { "signed in" } else { "Claude CLI is not using subscription OAuth" };
}
fn status() -> const u8[:] {
    var data: u8[>..] = [];
    let rc = run("auth status --json", "", 10, data);
    if rc == 127 { return "Claude CLI not installed"; }
    return auth_status(data);
}
fn login() -> bool {
    let tui = tv::active;
    if tui { tv::leave(); }
    let rc = sys::system(str(CLI, "auth login --claudeai"));
    if tui { tv::enter(); tv::draw(); }
    if rc == 127 { ui::error("Install Claude Code first: https://code.claude.com/docs/en/setup"); return false; }
    guard rc == 0 else { ui::error("Claude login failed or was cancelled"); return false; }
    let s = status();
    guard s == "signed in" else { ui::error(s); return false; }
    return true;
}
fn logout() {
    guard ui::confirm("Sign out of the shared Claude Code CLI account too?") else { return; }
    var ignored: u8[>..] = [];
    if run("auth logout", "", 10, ignored) == 0 { ui::info("Signed out of Claude Code"); }
    else { ui::error("Claude logout failed; run claude auth logout in your terminal"); }
}
