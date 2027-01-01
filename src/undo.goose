// File checkpoints for /undo. OWNER: agent-tools lane. Keep signatures stable.
// Layout: <home>/checkpoints/<session>/<n>/{label, manifest, f<i>}
// manifest lines: "<i>\t<E|N>\t<path>"  (E: existed, original bytes in f<i>; N: did not exist)
namespace undo;
import std;
import os;
import src.types;
import src.sys;
import src.tools_path;

// Label of the current user turn; its checkpoint dir is created lazily on the first snapshot.
var cur_label: u8[>..] = [];
var cur_n:     i64     = 0; // 0: no checkpoint dir created for this turn yet

fn session_dir(cfg: const jc::Config&, out: u8[>..]&) {
    out.append(cfg.home); out.append("/checkpoints/");
    out.append(if cfg.session_id.len > 0 { cfg.session_id[..] } else { "default" });
}

fn mkdirs(path: const u8[:]) {
    for i in 1..path.len { if path[i] == '/' { ::make_dir(path[..i]); } }
    ::make_dir(path);
}

// Highest checkpoint number in the session dir (0 if none).
fn max_n(cfg: const jc::Config&) -> i64 {
    var d:     u8[>..] = []; session_dir(cfg, d);
    var names: u8[>..] = [];
    if !::list_dir(d, names) { return 0; }
    var m: i64 = 0;
    each_split(names, '\n') { let v, ok = parse_int(it); if ok && v > m { m = v; } };
    return m;
}

fn cp_dir(cfg: const jc::Config&, n: i64, out: u8[>..]&) { session_dir(cfg, out); out.push('/'); format(out, n); }

// Call before a tool modifies `path` (absolute). Records its current content (or that it did not exist)
// in the checkpoint of the current turn. Cheap no-op if already recorded this turn.
fn snapshot(cfg: const jc::Config&, path: const u8[:]) { var w: u8[>..] = []; snapshot_ok(cfg, path, w); }

// Like snapshot; on failure appends a warning (leading newline) to warn and returns false.
// Paths are keyed by their normalized absolute form. An existing but unreadable file is not recorded.
// Neither is a file the tools may not write: /undo would not restore it.
fn snapshot_ok(cfg: const jc::Config&, path0: const u8[:], warn: u8[>..]&) -> bool {
    guard cfg.home.len > 0 else { return true; }   // no state dir configured: tracking disabled
    var path: u8[>..] = []; tpath::norm(path0, path);
    var wd:   u8[>..] = []; var rel: u8[>..] = []; var why: u8[>..] = [];
    if !tpath::check_write_at(cfg, path, wd, rel, why) { warn.append(str("\n[undo: ", why, "; change not tracked]")); return false; }
    var data: u8[>..] = [];
    return record(cfg, path, sys::at_read(wd, rel, data), data, warn);
}

// snapshot_ok for a tool that has read the file already: `was` is what sys::at_read said of it, `data` its content.
fn record(cfg: const jc::Config&, path0: const u8[:], was: i32, data: const u8[:], warn: u8[>..]&) -> bool {
    guard cfg.home.len > 0 else { return true; }
    var path: u8[>..] = []; tpath::norm(path0, path);
    if find(path, "\n") >= 0 || find(path, "\t") >= 0 {
        warn.append("\n[undo: path contains a tab/newline; change not tracked]"); return false;
    }
    let present = was == tpath::AT_OK;
    if !present && was != tpath::AT_ABSENT {
        warn.append(str("\n[undo: cannot read ", path, " before change; it will not be restorable by /undo]"));
        return false;
    }
    if cur_n == 0 {
        cur_n = max_n(cfg) + 1;
        var d: u8[>..] = []; cp_dir(cfg, cur_n, d);
        mkdirs(d);
        ::write_file(str(d, "/label"), if cur_label.len > 0 { cur_label[..] } else { "(tool call)" });
        ::write_file(str(d, "/manifest"), "");
    }
    var d:     u8[>..] = []; cp_dir(cfg, cur_n, d);
    var man:   u8[>..] = []; ::read_file(str(d, "/manifest"), man);
    var count: i64     = 0; var seen = false;
    each_split(man, '\n') {
        guard it.len > 0;
        count++;
        let _i, rest, _h = split_once(it, '\t');
        let _k, p, _h2 = split_once(rest, '\t');
        if p == path { seen = true; }
    };
    guard !seen else { return true; }
    if present && !::write_file(str(d, "/f", count), data) {
        warn.append(str("\n[undo: cannot store backup of ", path, "; change not tracked]"));
        return false;
    }
    ::append_file(str(d, "/manifest"), str(count, "\t", if present { "E" } else { "N" }, "\t", path, "\n"));
    return true;
}

// Deletes a checkpoint dir (flat: files only) without a shell.
fn remove_dir(d: const u8[:]) {
    var names: u8[>..] = [];
    if ::list_dir(d, names) { each_split(names, '\n') { if it.len > 0 { ::delete_file(str(d, "/", it)); } }; }
    ::delete_dir(d);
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
        var d:   u8[>..] = []; cp_dir(cfg, n, d);
        var man: u8[>..] = [];
        if ::read_file(str(d, "/manifest"), man) && trim(man).len > 0 {
            var label: u8[>..] = []; ::read_file(str(d, "/label"), label);
            out.append(str("undid checkpoint ", n, " \"", label, "\":\n"));
            var failed: i64 = 0;
            each_split(man, '\n') {
                guard it.len > 0;
                let i, rest, _h = split_once(it, '\t');
                let k, p, _h2 = split_once(rest, '\t');
                // The path gets the check of a write again and is reached the way a write reaches it: the tree may
                // have changed since the checkpoint, and a session resumed elsewhere is in another project.
                var wd: u8[>..] = []; var rel: u8[>..] = []; var why: u8[>..] = [];
                if !tpath::check_write_at(cfg, p, wd, rel, why) {}
                else if k == "E" {
                    var data: u8[>..] = [];
                    if !::read_file(str(d, "/f", i), data) { out.append(str("  SKIPPED ", p, " (backup missing)\n")); }
                    else {
                        let w = sys::at_write(wd, rel, data, 0);
                        if w == tpath::AT_OK { out.append(str("  restored ", p, "\n")); }
                        else if w == tpath::AT_LINK { tpath::link_met(p, why); }
                        else { failed++; out.append(str("  FAILED to restore ", p, "\n")); }
                    }
                } else if sys::at_unlink(wd, rel) == tpath::AT_LINK { tpath::link_met(p, why); }
                else { out.append(str("  deleted ", p, " (did not exist before)\n")); }
                if why.len > 0 { failed++; out.append(str("  ", why, "\n")); }
            };
            out.append("note: changes made by bash commands are not tracked and were not undone");
            // A failed restore keeps the checkpoint: it holds the only copy of the original content.
            if failed > 0 { out.append(str("\ncheckpoint ", n, " was kept because ", failed, " file(s) could not be restored; fix the cause and run /undo again")); return true; }
            remove_dir(d);
            if n == cur_n { cur_n = 0; }
            return true;
        }
        remove_dir(d);
        n--;
    }
    out.append("nothing to undo (only write/edit/multiedit changes are tracked, not bash)");
    return false;
}

// Appends one line per checkpoint, newest first: "<n>. <label> (<k> files)".
fn list(cfg: const jc::Config&, out: u8[>..]&) {
    var n = max_n(cfg);
    while n > 0 {
        var d:   u8[>..] = []; cp_dir(cfg, n, d);
        var man: u8[>..] = [];
        if ::read_file(str(d, "/manifest"), man) {
            var k:     i64     = 0; each_split(man, '\n') { if it.len > 0 { k++; } };
            var label: u8[>..] = []; ::read_file(str(d, "/label"), label);
            out.append(str(n, ". ", label, " (", k, " files)\n"));
        }
        n--;
    }
}
