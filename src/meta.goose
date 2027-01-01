// What a session started from and what it cost: <home>/sessions/<id>.meta (JSON). Used by replay, background jobs
// and the injection guard. Never holds prompts or answers.
namespace meta;
import std;
import os;
import json;
import src.types;
import src.sys;
import src.gitinfo;

struct M { head: u8[..64] = "", dirty: bool = false, cwd: u8[..1024] = "", model: u8[..160] = "", until: u8[..2048] = "",
           cost: f64 = 0.0, secs: f64 = 0.0, taint: u8[..256] = "" }

var cur:       M       = M {};
var sid:       u8[>..] = [];   // session cur belongs to
var base_cost: f64     = 0.0;  // cost of this session before this process
var base_secs: f64     = 0.0;
var t0:        f64     = 0.0;

fn path_of(cfg: const jc::Config&, id: const u8[:], out: u8[>..]&) { out.append(str(cfg.home, "/sessions/", id, ".meta")); }

fn put<D>(dst: D&, s: const u8[:], cap: i64) { dst.clear(); if s.len <= cap { dst.append(s); } }

fn load(cfg: const jc::Config&, id: const u8[:], m: M&) -> bool {
    var p: u8[>..] = []; path_of(cfg, id, p);
    var t: u8[>..] = [];
    guard ::read_file(p, t) else { return false; }
    var r = json::reader(t); var sc: u8[>..] = [];
    json::each_member(r) { k =>
        sc.clear();
        if k == "head" { put(m.head, json::read_string(r, sc), 64); }
        else if k == "dirty" { m.dirty = json::read_bool(r); }
        else if k == "cwd" { put(m.cwd, json::read_string(r, sc), 1024); }
        else if k == "model" { put(m.model, json::read_string(r, sc), 160); }
        else if k == "until" { put(m.until, json::read_string(r, sc), 2048); }
        else if k == "cost_usd" { m.cost = json::read_number(r); }
        else if k == "seconds" { m.secs = json::read_number(r); }
        else if k == "untrusted" { put(m.taint, json::read_string(r, sc), 256); }
        else { json::skip(r); }
    };
    return json::finish(r);
}

fn write(cfg: const jc::Config&, id: const u8[:], m: const M&) -> bool {
    var o: u8[>..] = []; o.push('{');
    json::format_key(o, "head"); json::format_string(o, m.head); o.push(',');
    json::format_key(o, "dirty"); json::format_bool(o, m.dirty); o.push(',');
    json::format_key(o, "cwd"); json::format_string(o, m.cwd); o.push(',');
    json::format_key(o, "model"); json::format_string(o, m.model); o.push(',');
    json::format_key(o, "until"); json::format_string(o, m.until); o.push(',');
    json::format_key(o, "cost_usd"); format_flt(o, m.cost, 6); o.push(',');
    json::format_key(o, "seconds"); format_flt(o, m.secs, 1); o.push(',');
    json::format_key(o, "untrusted"); json::format_string(o, m.taint); o.append("}\n");
    var p: u8[>..] = []; path_of(cfg, id, p);
    return sys::write_swap(p, o) != 0;   // no fsync: crash-safe, ~13-20 ms cheaper per step
}
fn save(cfg: const jc::Config&) { if sid.len > 0 { write(cfg, sid, cur); } }

// A session that continues a copy of another one: same start and same untrusted state, its own cost.
fn inherit(cfg: const jc::Config&, from: const u8[:], id: const u8[:]) -> bool {
    var m = M {};
    if sid == from { m = copy(cur); } else if !load(cfg, from, m) { return true; }
    m.cost = 0.0; m.secs = 0.0;
    return write(cfg, id, m);
}

// Start of a turn. The first one of a session records the commit it starts from. spent = this process' cost so far.
fn begin(cfg: const jc::Config&, model: const u8[:], until: const u8[:], spent: f64) {
    if sid != cfg.session_id {
        sid.clear(); sid.append(cfg.session_id);
        cur = M {};
        if !load(cfg, sid, cur) {
            put(cur.cwd, cfg.cwd, 1024);
            var h: u8[>..] = [];
            gitinfo::head_of(cfg.cwd, h);
            put(cur.head, trim(h), 64);
            var root: u8[>..] = []; var gd: u8[>..] = []; var cm: u8[>..] = [];
            if gitinfo::repo_of(cfg.cwd, root, gd, cm) {
                var o: u8[>..] = [];
                if sys::run(str(gitinfo::cmd(cfg.cwd), gitinfo::STATUS, "--porcelain 2>/dev/null"), cfg.cwd, 5000, o) == 0 {
                    cur.dirty = trim(o).len > 0;
                }
            }
        }
        base_cost = cur.cost - spent; base_secs = cur.secs;
        t0 = ::time();
    } else { base_secs = cur.secs; t0 = ::time(); }
    put(cur.model, model, 160);
    put(cur.until, until, 2048);
}

fn update(cfg: const jc::Config&, spent: f64) {
    gitinfo::forget();   // the commands of the turn may have changed the repository's config
    cur.cost = base_cost + spent;
    cur.secs = base_secs + (::time() - t0);
    save(cfg);
}
