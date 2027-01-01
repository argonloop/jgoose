// Proof of done. With a check command set (--until, /until) a turn ends only when the check exits 0, and then a receipt
// is written: <home>/receipts/<session>-<n>.json, with an ML-DSA signature next to it when keys exist.
namespace proof;
import std;
import os;
import json;
import src.types;
import src.sys;
import src.audit;
import src.pqcrypto;
import src.gitinfo;
import src.mcp_rpc;

var check:     u8[>..] = [];      // the command, empty = off
var max_tries: i64     = 10;
var tries:     i64     = 0;       // of the current turn
var passed:    bool    = false;
var receipt:   u8[>..] = [];      // path of the last receipt

var top:        u8[>..] = [];     // git top level, empty outside a repo
var start_head: u8[>..] = [];
var before:     u8[>..] = [];     // snapshot() at the start of the turn
var blind:      bool    = false;  // git could not list the changed files
var started:    i64     = 0;
var task:       u8[>..] = [];     // what the user asked for
var carry_for:  u8[>..] = [];     // session whose check is still owed because plan mode was on

// The next turn of this session goes on from the same start, so that its receipt covers this turn too.
fn carry(cfg: const jc::Config&) { carry_for.clear(); carry_for.append(cfg.session_id); }
fn carried(cfg: const jc::Config&) -> bool { return check.len > 0 && carry_for.len > 0 && carry_for == cfg.session_id; }

let CHECK_MS: i64 = 600000;
let OUT_MAX:  i64 = 8000;
let FAIL_MARK = "[jgoose] The check failed";

// "<sha256|deleted> <path>" for every file that differs from commit start_head.
fn snapshot(out: u8[>..]&) {
    guard top.len > 0 && start_head.len > 0 else { return; }
    var names: u8[>..] = [];
    let g = str(gitinfo::cmd(top), "-c core.quotePath=false ");
    var h: u8[>..] = []; mcprpc::shell_quote(h, start_head);   // an argument, whatever it holds
    // git can fail, for one when a filter that the repository requires is off (gitinfo::cmd): the receipt says so
    if sys::run(str("n=$({ ", g, "diff --no-ext-diff --no-textconv --name-only ", h, " && ", g, "ls-files --others --exclude-standard; } 2>/dev/null) || exit 1; printf '%s\\n' \"$n\" | sort -u | head -1000"), top, 30000, names) != 0 {
        blind = true; return;
    }
    each_split(names, '\n') { if it.len > 0 { state_line(it, out); } };
}
fn state_line(path: const u8[:], out: u8[>..]&) {
    var d: u8[>..] = []; var h: u8[>..] = [];
    if ::read_file(str(top, "/", path), d) && pq::sha256_hex(d, h) { out.append(str(h, " ", path, "\n")); }
    else { out.append(str("deleted ", path, "\n")); }
}
// Files that differed at the start and no longer do: the turn put them back or deleted them.
fn add_restored(after: u8[>..]&) {
    var more: u8[>..] = [];
    each_split(before, '\n') { l =>
        let _h, p, _f = split_once(l, ' ');
        var seen = p.len == 0;
        each_split(after, '\n') { let _g, q, _e = split_once(it, ' '); if q == p { seen = true; } };
        if !seen { state_line(p, more); }
    };
    after.append(more);
}

fn begin(cfg: const jc::Config&, label: const u8[:]) {
    tries = 0; passed = false; receipt.clear();
    if carried(cfg) { task.append(str("\n\n", label)); return; }   // the receipt covers both turns
    carry_for.clear(); task.clear(); task.append(label); before.clear(); top.clear(); start_head.clear(); blind = false;
    started = ::time_ns() / 1000000;
    guard check.len > 0 else { return; }
    gitinfo::toplevel(cfg.cwd, top);
    if top.len > 0 { gitinfo::head_of(cfg.cwd, start_head); }
    snapshot(before);
}

fn has_line(text: const u8[:], line: const u8[:]) -> bool {
    var hit = false;
    each_split(text, '\n') { if it == line { hit = true; } };
    return hit;
}

// Runs the check once. Returns its exit code; on failure msg gets what to tell the model.
fn run(cfg: const jc::Config&, out: u8[>..]&, msg: u8[>..]&) -> i32 {
    tries++;
    let code = sys::run(check, cfg.cwd, CHECK_MS, out);
    if code != 0 {
        var from = max(0, out.len - OUT_MAX);
        while from < out.len && (out[from] & 0xC0) == 0x80 { from++; }
        msg.append(str(FAIL_MARK, " (exit code ", code, "), so the task is not finished:\n$ ", check, "\n", trim_end(out[from..]),
                       "\n\nFix the cause and finish the task. Do not weaken, skip or delete the check or its tests."));
    }
    return code;
}

// Returns what went wrong, empty when the receipt is saved (and signed, when there are keys).
fn write_receipt(cfg: const jc::Config&, task: const u8[:], output: const u8[:], cost: f64) -> u8[>..] {
    passed = true;
    let dir = str(cfg.home, "/receipts");
    ::make_dir(cfg.home); ::make_dir(dir);
    var n = 1;
    while ::file_exists(str(dir, "/", cfg.session_id, "-", n, ".json")) { n++; }
    let path = str(dir, "/", cfg.session_id, "-", n, ".json");
    gitinfo::forget();   // the commands of the turn may have changed the repository's config
    var oh:    u8[>..] = []; pq::sha256_hex(output, oh);
    var after: u8[>..] = []; snapshot(after); add_restored(after);
    var ap:    u8[>..] = []; audit::path_of(cfg, cfg.session_id, ap);
    var at:    u8[>..] = []; ::read_file(ap, at);
    var head:  u8[>..] = []; audit::last_hash(at, head);
    var recs = 0; for c in at { if c == '\n' { recs++; } }
    var o: u8[>..] = []; o.append("{\n  ");
    json::format_key(o, "jgoose"); json::format_string(o, jc::VERSION); o.append(",\n  ");
    json::format_key(o, "session"); json::format_string(o, cfg.session_id); o.append(",\n  ");
    json::format_key(o, "task"); json::format_string(o, task); o.append(",\n  ");
    json::format_key(o, "model"); json::format_string(o, cfg.model); o.append(",\n  ");
    json::format_key(o, "directory"); json::format_string(o, cfg.cwd); o.append(",\n  ");
    json::format_key(o, "check"); json::format_string(o, check); o.append(",\n  ");
    json::format_key(o, "exit_code"); o.append("0,\n  ");
    json::format_key(o, "attempts"); json::format_int(o, tries); o.append(",\n  ");
    json::format_key(o, "check_output_sha256"); json::format_string(o, oh); o.append(",\n  ");
    json::format_key(o, "started_ms"); json::format_int(o, started); o.append(",\n  ");
    json::format_key(o, "finished_ms"); json::format_int(o, ::time_ns() / 1000000); o.append(",\n  ");
    json::format_key(o, "cost_usd"); format_flt(o, cost, 6); o.append(",\n  ");
    json::format_key(o, "start_commit"); json::format_string(o, start_head); o.append(",\n  ");
    json::format_key(o, "audit_records"); json::format_int(o, recs); o.append(",\n  ");
    json::format_key(o, "audit_head"); json::format_string(o, head); o.append(",\n  ");
    json::format_key(o, "files_known"); json::format_bool(o, start_head.len > 0 && !blind); o.append(",\n  ");
    json::format_key(o, "files"); o.push('[');
    var first = true;
    each_split(after, '\n') {
        if it.len > 0 && !has_line(before, it) {
            let h, p, _f = split_once(it, ' ');
            o.append(if first { "\n    {" } else { ",\n    {" }); first = false;
            json::format_key(o, "path"); json::format_string(o, p); o.push(',');
            json::format_key(o, "sha256"); json::format_string(o, h); o.push('}');
        }
    };
    o.append("]\n}\n");
    guard ::write_file_atomic(path, o) else { return str("its receipt could not be saved: ", path); }
    receipt.append(path); carry_for.clear();
    if !pq::sign_file(cfg, o, str(path, ".sig")) && pq::have_keys(cfg) { return str("its receipt could not be signed: ", path); }
    return [];
}

// Checks a receipt: its signature, and that this session's audit log is intact and contains its last record.
fn verify(cfg: const jc::Config&, path: const u8[:], pub_path: const u8[:], out: u8[>..]&) -> bool {
    var t: u8[>..] = [];
    guard ::read_file(path, t) else { out.append(str("cannot read ", path, "\n")); return false; }
    var r = json::reader(t); var sc: u8[>..] = [];
    var sess: u8[>..] = []; var chk: u8[>..] = []; var head: u8[>..] = []; var recs: i64 = 0; var files: i64 = 0;
    json::each_member(r) { k =>
        sc.clear();
        if k == "session" { sess.append(json::read_string(r, sc)); }
        else if k == "check" { chk.append(json::read_string(r, sc)); }
        else if k == "audit_head" { head.append(json::read_string(r, sc)); }
        else if k == "audit_records" { recs = json::read_int(r); }
        else if k == "files" { json::each_element(r) { files++; json::skip(r); }; }
        else { json::skip(r); }
    };
    guard json::finish(r) && sess.len > 0 && chk.len > 0 else { out.append("not a jgoose receipt\n"); return false; }
    out.append(str("check passed: ", chk, "\nsession ", sess, ", ", files, " changed file", if files == 1 { "" } else { "s" }, ", ", recs, " tool calls\n"));
    var sig: u8[>..] = [];
    if !::read_file(str(path, ".sig"), sig) { out.append("signature: NONE, so anyone could have written this file (run `jgoose keys init` to sign receipts)\n"); return false; }
    var v: i64 = -1;
    if pub_path.len > 0 {
        var k: u8[>..] = [];
        guard ::read_file(pub_path, k) else { out.append(str("cannot read ", pub_path, "\n")); return false; }
        if pq::available() { v = if pq::native_verify(k, t, sig) == 0 { 1 } else { 0 }; }
    } else { v = pq::verify(cfg, t, sig); }
    if v == 0 { out.append("signature: BAD (changed after signing, or another key)\n"); return false; }
    if v < 0 { out.append("signature: cannot be checked (no public key; use --pub <dsa.pub>)\n"); return false; }
    out.append("signature: valid (ML-DSA-65)\n");
    var ap: u8[>..] = []; audit::path_of(cfg, sess, ap);
    var at: u8[>..] = [];
    if !::read_file(ap, at) { out.append("audit log: not on this machine\n"); return true; }
    if recs == 0 { return true; }
    var rep: u8[>..] = [];
    if !audit::verify_text(cfg, at, str(ap, ".head.sig"), rep) || find(at, str("\"hash\":\"", head, "\"")) < 0 {
        out.append(str("audit log: DOES NOT MATCH the receipt\n", rep)); return false;
    }
    out.append("audit log: intact and contains this run\n");
    return true;
}

// `jgoose receipt [list | verify FILE [--pub KEY] | FILE]`
fn cmd(cfg: const jc::Config&, argv: const u8[:][:], out: u8[>..]&) -> bool {
    let dir = str(cfg.home, "/receipts");
    if argv.len == 0 || argv[0] == "list" {
        var names: u8[>..] = []; ::list_dir(dir, names);
        var n = 0;
        each_split(names, '\n') { if ends_with(it, ".json") { n++; out.append(str(dir, "/", it, "\n")); } };
        if n == 0 { out.append("no receipts yet (run a task with --until \"<check command>\")\n"); }
        return true;
    }
    if argv[0] == "verify" && argv.len == 2 { return verify(cfg, argv[1], "", out); }
    if argv[0] == "verify" && argv.len == 4 && argv[2] == "--pub" { return verify(cfg, argv[1], argv[3], out); }
    if argv.len == 1 && ::read_file(argv[0], out) { return true; }
    out.append("usage: jgoose receipt [list] | receipt FILE | receipt verify FILE [--pub dsa.pub]\n");
    return false;
}
