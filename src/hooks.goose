// User hooks around tool calls. OWNER: agent-tools lane. Keep signatures stable.
// Config (Claude Code format) from <cfg.home>/hooks.json and <cfg.cwd>/.jgoose/hooks.json:
//   {"hooks":{"PreToolUse":[{"matcher":"bash|edit","hooks":[{"type":"command","command":"...","required":true}]}],"PostToolUse":[...]}}
// The hook gets {"hook_event_name","tool_name","tool_input","tool_output"?} on stdin.
// Exit 2 blocks (PreToolUse) / is feedback (PostToolUse); output becomes the reason. Timeout 60s.
// A hook that fails (cannot start, times out, any other exit code) is never silent: the user gets a warning, and a
// PreToolUse hook marked "required": true blocks the call, because a policy that did not run has not allowed anything.
namespace hooks;
import std;
import os;
import json;
import src.types;
import src.sys;
import src.tools_path;
import src.tui_view;

var timeout_ms: i64     = 60000; // a variable for the tests
var warn:       u8[>..] = [];    // hooks that failed in the last pre_tool/post_tool; the caller shows and clears it

fn files(cfg: const jc::Config&, out: u8[>..]&) {
    out.append(str(cfg.home, "/hooks.json\n"));
    var pf: u8[>..] = []; project_file(cfg, pf);
    if is_project(cfg, pf) { out.append(pf); out.push('\n'); }
}

// True for the project's hooks file, which needs trust. The user's own <home>/hooks.json never does, also when the
// project directory is the home directory and both are the same file. (The default home ends in "/.jgoose" too, so
// the path's ending alone cannot tell them apart.)
fn is_project(cfg: const jc::Config&, path: const u8[:]) -> bool {
    var pf: u8[>..] = []; project_file(cfg, pf);
    return path == pf && path != str(cfg.home, "/hooks.json");
}

// ---- project hook trust: <home>/trusted_hooks lines "<content as hex>\t<normalized cwd>" ----
// The whole content is stored, not a hash: the stdlib hash is made for hash tables and a file with a chosen hash is
// easy to build, and SHA-256 is missing in builds with an older OpenSSL.

fn project_file(cfg: const jc::Config&, out: u8[>..]&) { out.append(str(cfg.cwd, "/.jgoose/hooks.json")); }

fn trust_line(cfg: const jc::Config&, text: const u8[:], out: u8[>..]&) {
    let digits = "0123456789abcdef";
    for c in text { out.push(digits[(c >> 4) as i64]); out.push(digits[(c & 15) as i64]); }
    out.push('\t'); tpath::norm(cfg.cwd, out);
}

// True if the project hooks file exists and its exact content was trusted for this directory.
fn project_trusted(cfg: const jc::Config&) -> bool {
    var pf:   u8[>..] = []; project_file(cfg, pf);
    var text: u8[>..] = [];
    guard ::read_file(pf, text) else { return false; }
    return text_trusted(cfg, text);
}

// True if exactly this text was trusted for this directory.
fn text_trusted(cfg: const jc::Config&, text: const u8[:]) -> bool {
    var want:  u8[>..] = []; trust_line(cfg, text, want);
    var store: u8[>..] = []; ::read_file(str(cfg.home, "/trusted_hooks"), store);
    var ok = false;
    each_split(store, '\n') { if it == want { ok = true; } };
    return ok;
}

// Appends a notice if ./.jgoose/hooks.json exists but is not trusted (so its hooks are skipped). Empty otherwise.
fn untrusted_notice(cfg: const jc::Config&, out: u8[>..]&) {
    var pf: u8[>..] = []; project_file(cfg, pf);
    guard is_project(cfg, pf) && ::file_exists(pf) && !project_trusted(cfg) else { return; }
    out.append(str("project hooks in ", pf, " are not trusted and will not run. Review the file, then run /hooks trust to enable them (re-trust after any change)."));
}

// Trusts the current content of ./.jgoose/hooks.json for this directory (for `/hooks trust`). Appends a message.
fn trust_project(cfg: const jc::Config&, out: u8[>..]&) -> bool {
    var pf:   u8[>..] = []; project_file(cfg, pf);
    var text: u8[>..] = [];
    if !::read_file(pf, text) { out.append(str("no project hooks file at ", pf)); return false; }
    if project_trusted(cfg) { out.append(str("already trusted: ", pf)); return true; }
    if !trust_text(cfg, text) { out.append("cannot write trust store"); return false; }
    out.append(str("trusted project hooks: ", pf));
    return true;
}

// Records this exact text as trusted for this directory.
fn trust_text(cfg: const jc::Config&, text: const u8[:]) -> bool {
    var line: u8[>..] = []; trust_line(cfg, text, line); line.push('\n');
    ::make_dir(cfg.home);
    return ::append_file(str(cfg.home, "/trusted_hooks"), line);
}

// True if matcher ("" / "*" / "a|b" / exact tool name) matches tool.
fn matches(matcher: const u8[:], tool: const u8[:]) -> bool {
    let m = trim(matcher);
    if m.len == 0 || m == "*" || m == ".*" { return true; }
    var hit = false;
    each_split(m, '|') { if trim(it) == tool { hit = true; } };
    return hit;
}

// Calls F(command) for every hook command of `event` matching `tool` in every config file.
fn each_command<F>(cfg: const jc::Config&, event: const u8[:], tool: const u8[:]) {
    each_hook(cfg, event, tool) { c, required => F(c); };
}

// The same with F(command, required): required is the hook's "required": true.
fn each_hook<F>(cfg: const jc::Config&, event: const u8[:], tool: const u8[:]) {
    var fl: u8[>..] = []; files(cfg, fl);
    each_split(fl, '\n') { path =>
        guard path.len > 0;
        var text: u8[>..] = [];
        guard ::read_file(path, text);
        guard !is_project(cfg, path) || text_trusted(cfg, text);
        var doc: json::Node[>..] = []; var dec: u8[>..] = [];
        let root, _err = json::parse(text, doc, dec);
        guard root;
        let ev = json::member(json::member(root, "hooks"), event);
        guard ev;
        json::each(ev) { group =>
            let m, _hm = json::as_string(json::member(group, "matcher"));
            if matches(m, tool) {
                let hs = json::member(group, "hooks");
                if hs {
                    json::each(hs) { h =>
                        let c, ok = json::as_string(json::member(h, "command"));
                        let req, hr = json::as_bool(json::member(h, "required"));
                        if ok && c.len > 0 { F(c, hr && req); }
                    };
                }
            }
        };
    };
}

// Runs one hook command with `input` on stdin. Returns exit code (-1 on spawn failure, 124 on timeout).
fn run_hook(cfg: const jc::Config&, cmd: const u8[:], input: const u8[:], out: u8[>..]&) -> i32 {
    sys::env_scrub(1);
    let h = sys::proc_open(cmd, cfg.cwd, 1);
    sys::env_scrub(0);
    if h < 0 { out.append(str("cannot start hook: ", cmd)); return -1; }
    let start = ::clock();   // the time to hand over the input counts: a hook that never reads it would block here
    let sent = sys::proc_write_within(h, input, timeout_ms);
    sys::proc_close_stdin(h);
    var code: i32 = 0;
    loop {
        if sent == -2 || (::clock() - start) * 1000.0 > timeout_ms {
            sys::proc_kill(h); sys::proc_close(h);
            out.append(str("\nhook timed out after ", timeout_ms / 1000, "s: ", cmd));
            return 124;
        }
        let r = sys::proc_read(h, 100, out);
        if r != 1 { break; }
    }
    code = sys::proc_exit_code(h);
    sys::proc_close(h);
    return code;
}

// What an exit code other than 0 and 2 means, in words.
fn failure(code: i32) -> u8[..48] {
    var s: u8[..48] = [];
    if code == -1 { s.append("could not be started"); }
    else if code == 124 { s.append("timed out"); }
    else if code == 127 || code == 126 { s.append("command not found or not executable"); }
    else { s.append(str("exit code ", code)); }
    return s;
}
fn failed(event: const u8[:], cmd: const u8[:], code: i32) {
    if warn.len > 0 { warn.push('\n'); }
    warn.append(str(event, " hook failed (", failure(code), "), the call went ahead: ", cmd));
}

fn payload(event: const u8[:], tool: const u8[:], input: const u8[:], output: const u8[:], with_output: bool, out: u8[>..]&) {
    out.append("{\"hook_event_name\":"); json::format_string(out, event);
    out.append(",\"tool_name\":"); json::format_string(out, tool);
    out.append(",\"tool_input\":");
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let t = trim(input);
    let root, _e = json::parse(if t.len > 0 { t } else { "{}" }, doc, dec);
    if root { out.append(if t.len > 0 { t } else { "{}" }); } else { json::format_string(out, input); }
    if with_output { out.append(",\"tool_output\":"); json::format_string(out, output); }
    out.push('}');
}

// Both run for calls that agent::gate let through, whatever the mode is by then: plan mode refuses a call before its hooks.
// Runs PreToolUse hooks matching `tool`. Returns false (and appends the reason) if a hook blocks the call.
fn pre_tool(cfg: const jc::Config&, tool: const u8[:], input: const u8[:], reason: u8[>..]&) -> bool {
    var p: u8[>..] = [];   // built for the first hook that runs: most calls match none
    var ok = true;
    each_hook(cfg, "PreToolUse", tool) { c, required =>
        if ok {
            if p.len == 0 { payload("PreToolUse", tool, input, "", false, p); }
            var o: u8[>..] = [];
            let code = run_hook(cfg, c, p, o);
            if code == 2 {
                ok = false;
                reason.append(str("blocked by PreToolUse hook (", c, "): ", trim(o)));
            } else if code != 0 && required {
                ok = false;
                reason.append(str("blocked: the required PreToolUse hook failed (", failure(code), "): ", c));
                if trim(o).len > 0 { reason.append(str("\n", trim(o))); }
            } else if code != 0 {
                failed("PreToolUse", c, code);
            }
        }
    };
    return ok;
}

// Runs PostToolUse hooks matching `tool`; may append hook output to `output`.
fn post_tool(cfg: const jc::Config&, tool: const u8[:], input: const u8[:], output: u8[>..]&, ok: bool) {
    var p:     u8[>..] = [];
    var extra: u8[>..] = [];
    each_hook(cfg, "PostToolUse", tool) { c, required =>
        if p.len == 0 { payload("PostToolUse", tool, input, output, true, p); }
        var o: u8[>..] = [];
        let code = run_hook(cfg, c, p, o);
        if code != 0 && code != 2 { failed("PostToolUse", c, code); }
        let t = trim(o);
        if t.len > 0 { extra.append(str("\n[PostToolUse hook", if code == 2 { " feedback" } else { "" }, "] ", t)); }
    };
    output.append(extra);
}

// Human-readable list of configured hooks for /hooks.
fn status(cfg: const jc::Config&, out: u8[>..]&) {
    let start = out.len;
    var fl: u8[>..] = []; files(cfg, fl);
    each_split(fl, '\n') { path =>
        guard path.len > 0;
        var text: u8[>..] = [];
        guard ::read_file(path, text);
        var doc: json::Node[>..] = []; var dec: u8[>..] = [];
        let root, err = json::parse(text, doc, dec);
        if !root { out.append(str(path, ": invalid JSON: ", err, "\n")); }
        guard root;
        let untrusted = is_project(cfg, path) && !text_trusted(cfg, text);
        out.append(str(path, if untrusted { " (UNTRUSTED, not run; /hooks trust to enable):\n" } else { ":\n" }));
        let hk = json::member(root, "hooks");
        guard hk;
        json::each(hk) { ev =>
            json::each(ev) { group =>
                let m, _hm = json::as_string(json::member(group, "matcher"));
                let hs = json::member(group, "hooks");
                if hs {
                    json::each(hs) { h =>
                        let c, _ok = json::as_string(json::member(h, "command"));
                        out.append(str("  ", ev.key, " [", if m.len > 0 { m } else { "*" }, "] ", c, "\n"));
                    };
                }
            };
        };
    };
    if out.len == start { out.append("no hooks configured (~/.jgoose/hooks.json, ./.jgoose/hooks.json)"); }
}
