// Injection guard. Text from outside (web pages, search results, MCP servers, files outside the project) can carry
// instructions. Once a session has read some, --yes and "don't ask again" no longer cover actions that could leak or
// damage something; those ask again (headless: are refused). Exempt: commands the sandbox fully contains.
namespace inj;
import std;
import os;
import src.types;
import src.sys;
import src.ui;
import src.meta;
import src.sandbox;
import src.tools;

var off:     bool    = false;   // --no-guard, /guard off, JGOOSE_GUARD=off
var trusted: bool    = false;   // the user chose to trust this session in spite of it
var source:  u8[>..] = [];      // what was read first; empty = nothing untrusted so far
var sid:     u8[>..] = [];

fn init() {
    var e: u8[>..] = [];
    if ::env("JGOOSE_GUARD", e) && e == "off" { off = true; }
}
fn active() -> bool { return !off && !trusted && source.len > 0; }

// True when a real sandbox keeps commands off the network: what one prints cannot come from there.
fn offline(cfg: const jc::Config&) -> bool {
    return sandbox::mode == sandbox::ON && sandbox::enforced && (sandbox::backend() != "bwrap" || !sandbox::host_socket(cfg));
}
// True when it also keeps them off local services and out of every place git takes programs from, so that nothing a
// command leaves behind runs later outside the sandbox. Only the strict profile does that, and git_safe is its word on
// git (sandbox::git_places). The checks of /try and bench ask this too: there is one rule for "contained".
fn contained(cfg: const jc::Config&) -> bool {
    return offline(cfg) && sandbox::strict && sandbox::git_safe;
}

// --yes and remembered tool names do not cover this mutating tool right now. Edits stay inside the project and can be undone.
fn suspends(cfg: const jc::Config&, name: const u8[:]) -> bool {
    guard active() else { return false; }
    if tools::is_edit(name) { return false; }
    if (name == "bash" || name == "subagent") && contained(cfg) { return false; }
    return true;
}

fn mark(cfg: const jc::Config&, what: const u8[:], tell: bool) {
    guard source.len == 0 else { return; }
    for c in what { if source.len < 200 { source.push(if c < 32 || c >= 127 { '?' } else { c }); } }
    if source.len == 0 { source.append("outside content"); }
    meta::put(meta::cur.taint, source, 256);
    guard !off else { return; }
    harden(cfg);
    if tell && cfg.auto_approve && !cfg.headless {
        ui::info(str("guard: read untrusted content (", source, "). ", if contained(cfg) { "Sandboxed commands keep running; other risky actions ask first." } else { "Risky actions ask first from now on." }, " /guard off disables this."));
    }
}

// Switches the sandbox's strict rules with the guard.
fn harden(cfg: const jc::Config&) {
    let want = active();
    if want { sys::setenv("JGOOSE_UNTRUSTED", source); }   // subagents and /try children start with it
    guard sandbox::strict != want else { return; }
    sandbox::strict = want;
    var w: u8[>..] = [];
    if sandbox::mode != sandbox::OFF { sandbox::apply(cfg, sandbox::mode, w); }
}

// Start of a turn: a new or resumed session starts with its own state. Call after meta::begin.
fn sync(cfg: const jc::Config&, history: const jc::Msg[:]) {
    guard sid != cfg.session_id else { return; }
    let first = sid.len == 0;
    sid.clear(); sid.append(cfg.session_id);
    source.clear(); trusted = false;
    var e: u8[>..] = [];
    if first && ::env("JGOOSE_UNTRUSTED", e) && e.len > 0 { mark(cfg, e, false); }
    if meta::cur.taint.len > 0 { e.clear(); e.append(meta::cur.taint); mark(cfg, e, false); }
    for m in history { for b in m.blocks { if b.kind == jc::TOOL_USE && external(b.name) { mark(cfg, b.name, false); } } }
    if source.len == 0 { sys::setenv("JGOOSE_UNTRUSTED", ""); }
    harden(cfg);
}

fn external(name: const u8[:]) -> bool { return name == "webfetch" || name == "websearch" || starts_with(name, "mcp__"); }

// Commands that usually print something from the network. Best effort: a command can always hide what it does.
fn fetches(cmd: const u8[:]) -> bool {
    for w in ["curl", "wget", "gh"] {
        var i = 0;
        loop {
            let f = find(cmd[i..], w);
            guard f >= 0 else { break; }
            let a = i + f; let b = a + w.len;
            if (a == 0 || !word(cmd[a - 1])) && (b == cmd.len || cmd[b] == ' ') { return true; }
            i = b;
        }
    }
    return false;
}
fn word(c: u8) -> bool { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.'; }

fn status(cfg: const jc::Config&, out: u8[>..]&) {
    out.append("injection guard: "); out.append(if off { "off" } else { "on" });
    if source.len == 0 { out.append("\nnothing untrusted read in this session"); return; }
    out.append(str("\nuntrusted content read: ", source));
    if off { return; }
    out.append(if trusted { "\nyou chose to trust this session" } else if contained(cfg) { "\nsandboxed commands run as usual; new sites, MCP tools and outside reads ask first" } else { "\nshell commands, MCP tools, subagents, new sites and outside reads ask first" });
}
