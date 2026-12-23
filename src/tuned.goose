// Wording tuned for one project by `jgoose tune`: extra lines for the system prompt and other descriptions for built-in
// tools. Kept in <home>/tuned/<sha256 of the repository's git folder>.json, never in the project: a clone must not bring its own.
// JGOOSE_TUNED=off ignores it, JGOOSE_TUNED=<file> uses that file instead (tune compares wordings this way).
namespace tuned;
import std;
import os;
import json;
import src.types;
import src.sys;
import src.gitinfo;
import src.pqcrypto;

let SYSTEM_MAX: i64 = 2000;
let DESC_MAX:   i64 = 600;
let TOOLS = ["bash", "read", "write", "edit", "multiedit", "webfetch", "websearch", "grep", "glob", "ls", "todo"];

struct Desc { name: u8[..16], text: u8[..600] }

var system:     u8[>..]   = [];
var descs:      Desc[>..] = [];
var loaded_for: u8[>..]   = [];   // working directory the wording belongs to; empty = not loaded yet

fn path_of(cfg: const jc::Config&, out: u8[>..]&) -> bool {
    var root:  u8[>..] = []; var gd: u8[>..] = []; var common: u8[>..] = [];
    var found: u8[>..] = []; var key: u8[>..] = [];
    if gitinfo::repo_of(cfg.cwd, root, gd, common) && common.len > 0 { found.append(common); } else { found.append(cfg.cwd); }   // worktrees share it
    sys::realpath_raw(found, key);
    if key.len == 0 { key.append(found); }
    var h: u8[>..] = [];
    guard pq::sha256_hex(key, h) else { return false; }
    out.append(str(cfg.home, "/tuned/", h, ".json"));
    return true;
}

fn is_tool(name: const u8[:]) -> bool { for t in TOOLS { if name == t[..] { return true; } } return false; }

// {"system": "...", "tools": {"bash": "..."}}. Anything else in it, or too much of it, is an error: nothing is cut silently.
fn parse(text: const u8[:], sy: u8[>..]&, ds: Desc[>..]&, err: u8[>..]&) -> bool {
    var r = json::reader(text); var sc: u8[>..] = [];
    json::each_member(r) { k =>
        if k == "system" { sc.clear(); sy.append(trim(json::read_string(r, sc))); }
        else if k == "tools" {
            json::each_member(r) { t =>
                var name: u8[>..] = []; name.append(t);
                sc.clear(); let d = trim(json::read_string(r, sc));
                if !is_tool(name) { if err.len == 0 { err.append(str("unknown tool: ", name)); } }
                else if d.len > DESC_MAX { if err.len == 0 { err.append(str("the description of ", name, " is longer than ", DESC_MAX, " bytes")); } }
                else if d.len > 0 { ds.push(Desc { name: name, text: d }); }
            };
        }
        else { if err.len == 0 { err.append(str("unknown key: ", k)); } json::skip(r); }
    };
    if !json::finish(r) { err.clear(); err.append(str("not valid JSON: ", json::message(r))); return false; }
    if err.len == 0 && sy.len > SYSTEM_MAX { err.append(str("system is longer than ", SYSTEM_MAX, " bytes")); }
    if err.len == 0 && sy.len == 0 && ds.len == 0 { err.append("it changes nothing"); }
    return err.len == 0;
}

// Once per process and directory, so every request of a session starts the same (prompt caching).
fn load(cfg: const jc::Config&) {
    guard loaded_for != cfg.cwd else { return; }
    loaded_for.clear(); loaded_for.append(cfg.cwd);
    system.clear(); descs.clear();
    var p: u8[>..] = []; var e: u8[>..] = [];
    if ::env("JGOOSE_TUNED", e) && e.len > 0 {
        if e == "off" { return; }
        p.append(e);
    } else if !path_of(cfg, p) { return; }
    var t: u8[>..] = [];
    guard ::read_file(p, t) else { return; }
    var err: u8[>..] = [];
    if !parse(t, system, descs, err) { system.clear(); descs.clear(); ::write_stderr(str("warning: tuned wording not used (", p, "): ", err, "\n")); }
}

// The description to send for a tool.
fn desc(name: const u8[:], standard: const u8[:], out: u8[>..]&) {
    for d in descs { if d.name[..] == name { out.append(d.text); return; } }
    out.append(standard);
}
