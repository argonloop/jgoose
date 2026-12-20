// Slash commands of the crypto lane (O4, O6): /audit, /keys. OWNER: that lane only.
// run() returns a commands action code: 0 NONE (handled, output shown via ui::), 2 SEND (send `prompt`
// as a user message), 4 RELOAD_VIEW (history replaced). help() appends "/help <name>" text, false if unknown.
namespace cmdau;
import std;
import os;
import src.types;
import src.ui;
import src.pqcrypto;
import src.audit;
import src.config;

// `jgoose keys [show|init [--force]]` and `jgoose audit [verify] [session]`. -1 when argv is neither.
// audit without a session uses the newest log in <home>/audit.
fn cli() -> i32 {
    let a = ::args();
    guard a.len >= 2 && (a[1] == "keys" || a[1] == "audit") else { return -1; }
    var cfg = config::new_config();
    var home: u8[>..] = [];
    if !::env("JGOOSE_HOME", home) || home.len == 0 { home.clear(); var h: u8[>..] = []; ::env("HOME", h); home.append(h); home.append("/.jgoose"); }
    cfg.home.append(home);
    var rest: u8[>..] = [];
    var i = 2; while i < a.len { if rest.len > 0 { rest.push(' '); } rest.append(a[i]); i++; }
    var out: u8[>..] = [];
    var ok = false;
    if a[1] == "keys" { ok = keys_cmd(cfg, rest, out); }
    else {
        var names: u8[>..] = []; ::list_dir(str(home, "/audit"), names);
        for n in split(names, '\n') { if ends_with(n, ".jsonl") { cfg.session_id.clear(); cfg.session_id.append(n[0..n.len - 6]); } }
        if cfg.session_id.len == 0 && !(starts_with(rest, "verify ") && rest.len > 7) { out.append(str("no audit logs in ", home, "/audit\n")); }
        else { ok = audit_cmd(cfg, rest, out); }
    }
    if ok { ::write_stdout(out); } else { ::write_stderr(out); }
    return if ok { 0 } else { 1 };
}

// Shared by the slash commands and `jgoose keys ...` / `jgoose audit ...`. Returns true on success.
fn keys_cmd(cfg: const jc::Config&, arg: const u8[:], out: u8[>..]&) -> bool {
    let a = trim(arg);
    if a == "init" || a == "init --force" {
        let ok = pq::init_keys(cfg, a == "init --force", out); out.push('\n');
        if ok { pq::show_keys(cfg, out); }
        return ok;
    }
    if a == "" || a == "show" { pq::show_keys(cfg, out); return true; }
    out.append("usage: /keys [show] | /keys init [--force]\n");
    return false;
}

fn audit_cmd(cfg: const jc::Config&, arg: const u8[:], out: u8[>..]&) -> bool {
    let a = trim(arg);
    if a == "verify" || starts_with(a, "verify ") {
        let s = trim(a[6..a.len]);
        return audit::verify(cfg, if s.len > 0 { s } else { cfg.session_id }, out);
    }
    if a == "" { audit::tail(cfg, cfg.session_id, 20, out); return true; }
    out.append("usage: /audit | /audit verify [session]\n");
    return false;
}

fn run(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, cmd: const u8[:], arg: const u8[:], prompt: u8[>..]&) -> i32 {
    var out: u8[>..] = [];
    let ok = if cmd == "keys" { keys_cmd(cfg, arg, out) } else { audit_cmd(cfg, arg, out) };
    while out.len > 0 && out[out.len - 1] == '\n' { out.pop(); }
    if ok { ui::info(out); } else { ui::error(out); }
    return 0;
}

fn help(name: const u8[:], out: u8[>..]&) -> bool {
    if name == "keys" {
        out.append("/keys [show]          algorithms, SHA-256 fingerprints and paths of your post-quantum keys\n/keys init [--force]  create ML-KEM-768 (session encryption) and ML-DSA-65 (signatures) keys in <home>/keys\n");
        return true;
    }
    if name == "audit" {
        out.append("/audit                last entries of this session's hash-chained tool audit log\n/audit verify [id]    recompute the chain and report the first broken link\n");
        return true;
    }
    return false;
}
