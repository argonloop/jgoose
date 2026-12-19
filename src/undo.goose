// File checkpoints for /undo. OWNER: agent-tools lane. Keep signatures stable.
// Layout: <home>/checkpoints/<session>/<n>/{label, manifest, f<i>}
// manifest lines: "<i>\t<E|N>\t<path>"  (E: existed, original bytes in f<i>; N: did not exist)
namespace undo;
import std;
import os;
import src.types;
import src.sys;

// Label of the current user turn; its checkpoint dir is created lazily on the first snapshot.
var cur_label: u8[>..] = [];
var cur_n: i64 = 0;   // 0: no checkpoint dir created for this turn yet

fn session_dir(cfg: const jc::Config&, out: u8[>..]&) {
    out.append(cfg.home); out.append("/checkpoints/");
    out.append(if cfg.session_id.len > 0 { cfg.session_id[..] } else { "default" });
}

fn mkdirs(path: const u8[:]) {
    for i in 1 .. path.len { if path[i] == '/' { ::make_dir(path[..i]); } }
    ::make_dir(path);
}

// Highest checkpoint number in the session dir (0 if none).
fn max_n(cfg: const jc::Config&) -> i64 {
    var d: u8[>..] = []; session_dir(cfg, d);
    var names: u8[>..] = [];
    if !::list_dir(d, names) { return 0; }
    var m: i64 = 0;
    each_split(names, '\n') { let v, ok = parse_int(it); if ok && v > m { m = v; } };
    return m;
}

fn cp_dir(cfg: const jc::Config&, n: i64, out: u8[>..]&) { session_dir(cfg, out); out.push('/'); format(out, n); }

// Call before a tool modifies `path` (absolute). Records its current content (or that it did not exist)
// in the checkpoint of the current turn. Cheap no-op if already recorded this turn.
fn snapshot(cfg: const jc::Config&, path: const u8[:]) {
    if cur_n == 0 {
        cur_n = max_n(cfg) + 1;
        var d: u8[>..] = []; cp_dir(cfg, cur_n, d);
        mkdirs(d);
        ::write_file(str(d, "/label"), if cur_label.len > 0 { cur_label[..] } else { "(tool call)" });
        ::write_file(str(d, "/manifest"), "");
    }
    var d: u8[>..] = []; cp_dir(cfg, cur_n, d);
    var man: u8[>..] = []; ::read_file(str(d, "/manifest"), man);
    var count: i64 = 0; var seen = false;
    each_split(man, '\n') {
        guard it.len > 0;
        count++;
        let _i, rest, _h = split_once(it, '\t');
        let _k, p, _h2 = split_once(rest, '\t');
        if p == path { seen = true; }
    };
    guard !seen else { return; }
    var data: u8[>..] = [];
    let existed = ::file_exists(path) && ::read_file(path, data);
    if existed { ::write_file(str(d, "/f", count), data); }
    ::append_file(str(d, "/manifest"), str(count, "\t", if existed { "E" } else { "N" }, "\t", path, "\n"));
}

// Starts a new checkpoint (called by agent::run_turn at the start of each user turn).
fn begin_turn(cfg: const jc::Config&, label: const u8[:]) {
    cur_label.clear();
    var t = trim(label);
    var n: i64 = 0;
    for c in t { if n >= 60 { break; } cur_label.push(if c == '\n' || c == '\t' { ' ' } else { c }); n++; }
    cur_n = 0;
}

// Restores every file changed in the most recent checkpoint that has changes; appends a summary. False if nothing to undo.
fn undo(cfg: const jc::Config&, out: u8[>..]&) -> bool {
    var n = max_n(cfg);
    while n > 0 {
        var d: u8[>..] = []; cp_dir(cfg, n, d);
        var man: u8[>..] = [];
        if ::read_file(str(d, "/manifest"), man) && trim(man).len > 0 {
            var label: u8[>..] = []; ::read_file(str(d, "/label"), label);
            out.append(str("undid checkpoint ", n, " \"", label, "\":\n"));
            each_split(man, '\n') {
                guard it.len > 0;
                let i, rest, _h = split_once(it, '\t');
                let k, p, _h2 = split_once(rest, '\t');
                if k == "E" {
                    var data: u8[>..] = []; ::read_file(str(d, "/f", i), data);
                    if ::write_file(p, data) { out.append(str("  restored ", p, "\n")); } else { out.append(str("  FAILED to restore ", p, "\n")); }
                } else {
                    ::delete_file(p);
                    out.append(str("  deleted ", p, " (did not exist before)\n"));
                }
            };
            out.append("note: changes made by bash commands are not tracked and were not undone");
            var o: u8[>..] = []; sys::run(str("rm -rf '", d, "'"), "", 10000, o);
            if n == cur_n { cur_n = 0; }
            return true;
        }
        var o: u8[>..] = []; sys::run(str("rm -rf '", d, "'"), "", 10000, o);
        n--;
    }
    out.append("nothing to undo (only write/edit/multiedit changes are tracked, not bash)");
    return false;
}

// Appends one line per checkpoint, newest first: "<n>. <label> (<k> files)".
fn list(cfg: const jc::Config&, out: u8[>..]&) {
    var n = max_n(cfg);
    while n > 0 {
        var d: u8[>..] = []; cp_dir(cfg, n, d);
        var man: u8[>..] = [];
        if ::read_file(str(d, "/manifest"), man) {
            var k: i64 = 0; each_split(man, '\n') { if it.len > 0 { k++; } };
            var label: u8[>..] = []; ::read_file(str(d, "/label"), label);
            out.append(str(n, ". ", label, " (", k, " files)\n"));
        }
        n--;
    }
}
