// User hooks around tool calls. OWNER: agent-tools lane. Keep signatures stable.
// Config (Claude Code format) from <cfg.home>/hooks.json and <cfg.cwd>/.jgoose/hooks.json:
//   {"hooks":{"PreToolUse":[{"matcher":"bash|edit","hooks":[{"type":"command","command":"..."}]}],"PostToolUse":[...]}}
// The hook gets {"hook_event_name","tool_name","tool_input","tool_output"?} on stdin.
// Exit 2 blocks (PreToolUse) / is feedback (PostToolUse); output becomes the reason. Timeout 60s.
namespace hooks;
import std;
import os;
import json;
import src.types;
import src.sys;

let TIMEOUT_MS: i64 = 60000;

fn files(cfg: const jc::Config&, out: u8[>..]&) {
    out.append(str(cfg.home, "/hooks.json\n"));
    out.append(str(cfg.cwd, "/.jgoose/hooks.json\n"));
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
    var fl: u8[>..] = []; files(cfg, fl);
    each_split(fl, '\n') { path =>
        guard path.len > 0;
        var text: u8[>..] = [];
        guard ::read_file(path, text);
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
                        if ok && c.len > 0 { F(c); }
                    };
                }
            }
        };
    };
}

// Runs one hook command with `input` on stdin. Returns exit code (-1 on spawn failure, 124 on timeout).
fn run_hook(cfg: const jc::Config&, cmd: const u8[:], input: const u8[:], out: u8[>..]&) -> i32 {
    let h = sys::proc_open(cmd, cfg.cwd, 1);
    if h < 0 { out.append(str("cannot start hook: ", cmd)); return -1; }
    sys::proc_write(h, input);
    sys::proc_close_stdin(h);
    let start = ::clock();
    var code: i32 = 0;
    loop {
        let r = sys::proc_read(h, 100, out);
        if r != 1 { break; }
        if (::clock() - start) * 1000.0 > TIMEOUT_MS {
            sys::proc_kill(h); sys::proc_close(h);
            out.append(str("\nhook timed out after 60s: ", cmd));
            return 124;
        }
    }
    code = sys::proc_exit_code(h);
    sys::proc_close(h);
    return code;
}

fn payload(event: const u8[:], tool: const u8[:], input: const u8[:], output: const u8[:], with_output: bool, out: u8[>..]&) {
    out.append("{\"hook_event_name\":"); json::format_string(out, event);
    out.append(",\"tool_name\":"); json::format_string(out, tool);
    out.append(",\"tool_input\":"); out.append(if trim(input).len > 0 { input } else { "{}" });
    if with_output { out.append(",\"tool_output\":"); json::format_string(out, output); }
    out.push('}');
}

// Runs PreToolUse hooks matching `tool`. Returns false (and appends the reason) if a hook blocks the call.
fn pre_tool(cfg: const jc::Config&, tool: const u8[:], input: const u8[:], reason: u8[>..]&) -> bool {
    var p: u8[>..] = []; payload("PreToolUse", tool, input, "", false, p);
    var ok = true;
    each_command(cfg, "PreToolUse", tool) { c =>
        if ok {
            var o: u8[>..] = [];
            if run_hook(cfg, c, p, o) == 2 {
                ok = false;
                reason.append(str("blocked by PreToolUse hook (", c, "): ", trim(o)));
            }
        }
    };
    return ok;
}

// Runs PostToolUse hooks matching `tool`; may append hook output to `output`.
fn post_tool(cfg: const jc::Config&, tool: const u8[:], input: const u8[:], output: u8[>..]&, ok: bool) {
    var p: u8[>..] = []; payload("PostToolUse", tool, input, output, true, p);
    var extra: u8[>..] = [];
    each_command(cfg, "PostToolUse", tool) { c =>
        var o: u8[>..] = [];
        let code = run_hook(cfg, c, p, o);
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
        out.append(str(path, ":\n"));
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
    if out.len == start { out.append("no hooks configured (~/.jcode-goose/hooks.json, ./.jgoose/hooks.json)"); }
}
