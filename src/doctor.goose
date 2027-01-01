// `jgoose doctor`: checks what most often stops jgoose from working (configuration, API key, TLS, sandbox, the
// home folder and who can read the keys). The report holds no key and shows the home folder as "~", so it can be
// pasted into a bug report. Exit 0: nothing wrong, 1: at least one FAIL line.
namespace doctor;
import std;
import os;
import src.types;
import src.sys;
import src.config;
import src.sandbox;
import src.oauth;
import src.dbglog;
import src.pqcrypto;

var bad = 0;

fn row(out: u8[>..]&, level: const u8[:], name: const u8[:], text: const u8[:]) {
    if level == "FAIL" { bad++; }
    out.append(level); out.append(if level == "ok" { "   " } else { " " });
    out.append(name); out.append(": "); out.append(text); out.push('\n');
}

// text with the user's home folder written as "~"
fn tilde(text: const u8[:], out: u8[>..]&) {
    var h: u8[>..] = [];
    guard ::env("HOME", h) && h.len > 1 else { out.append(text); return; }
    var from: i64 = 0;
    while from < text.len {
        let k = find(text[from..], h);
        if k < 0 { out.append(text[from..]); return; }
        out.append(text[from..from + k]); out.push('~');
        from += k + h.len;
    }
}

fn octal(mode: i32, out: u8[>..]&) {
    let m = mode as i64;
    out.push('0' + ((m / 64) % 8) as u8); out.push('0' + ((m / 8) % 8) as u8); out.push('0' + (m % 8) as u8);
}

fn key_name(provider: const u8[:]) -> const u8[:] {
    if provider == "anthropic" { return "ANTHROPIC_API_KEY"; }
    if provider == "openrouter" { return "OPENROUTER_API_KEY"; }
    return "OPENAI_API_KEY";
}

fn check_tls(out: u8[>..]&) {
    var t: u8[>..] = []; sys::tls_info(t);
    var level = "ok";
    if find(t, "REQUIRED BUT UNAVAILABLE") >= 0 || find(t, "could not be loaded") >= 0 { level = "FAIL"; }
    else if find(t, "off (library defaults)") >= 0 || find(t, "classical TLS only") >= 0 || find(t, "preferred (") >= 0 { level = "warn"; }
    each_split(trim(t), '\n') { row(out, level, "TLS", it); };
}

fn check_sandbox(cfg: const jc::Config&, out: u8[>..]&) {
    let b = sandbox::backend();
    if b == "none" { row(out, "warn", "sandbox", "no sandbox program found (bubblewrap or unshare): commands cannot be contained"); return; }
    if b == "unshare" { row(out, "warn", "sandbox", "unshare: the network is blocked but writes are not limited; install bubblewrap"); }
    else { row(out, "ok", "sandbox", str("backend ", b)); }
    if sys::is_macos() == 0 && sandbox::host_socket(cfg) {
        row(out, "warn", "sandbox", "a program on this machine listens on a socket that contained commands could reach; unattended runs ask instead");
    }
}

fn check_home(cfg: const jc::Config&, out: u8[>..]&) {
    var shown: u8[>..] = []; tilde(cfg.home, shown);
    if !::is_dir(cfg.home) {
        if sys::file_mode(cfg.home) >= 0 { row(out, "FAIL", "home", str(shown, " is not a folder: sessions and settings cannot be saved")); }
        else { row(out, "ok", "home", str(shown, " does not exist yet; the first run creates it")); }
        return;
    }
    if sys::can_write(cfg.home) != 1 { row(out, "FAIL", "home", str(shown, " cannot be written: sessions and settings will not be saved")); }
    else { row(out, "ok", "home", str(shown, " can be written")); }
    let ses = str(cfg.home, "/sessions");
    if !::is_dir(ses) && sys::file_mode(ses) >= 0 { row(out, "FAIL", "home", str(shown, "/sessions is not a folder: sessions cannot be saved")); }
    else if ::is_dir(ses) && sys::can_write(ses) != 1 { row(out, "FAIL", "home", str(shown, "/sessions cannot be written: sessions will not be saved")); }
    let cf = str(cfg.home, "/config.json");
    let cm = sys::file_mode(cf);
    if cm >= 0 && (((cm as i64) / 8) % 4 >= 2 || (cm as i64) % 4 >= 2) {
        var o: u8[>..] = []; octal(cm, o);
        row(out, "FAIL", "permissions", str(shown, "/config.json can be changed by other users (mode ", o, "); run: chmod 600 ", shown, "/config.json"));
    }
}

fn check_keys(cfg: const jc::Config&, out: u8[>..]&) {
    var shown: u8[>..] = []; tilde(cfg.home, shown);
    let d = str(cfg.home, "/keys");
    // the same rule as session::save: encrypted when the key pair is there, or JGOOSE_ENCRYPT=1 (which then makes one)
    var enc: u8[>..] = [];
    let forced = ::env("JGOOSE_ENCRYPT", enc) && enc == "1";
    if !::is_dir(d) {
        if sys::file_mode(d) >= 0 { row(out, "FAIL", "keys", str(shown, "/keys is not a folder: keys cannot be created or read there")); }
        else if forced { row(out, "ok", "keys", "none yet; JGOOSE_ENCRYPT=1 creates them at the first save"); }
        else { row(out, "ok", "keys", "none; sessions are saved unencrypted (`jgoose keys init` creates keys)"); }
        return;
    }
    let dm = sys::file_mode(d);
    var open_file: u8[>..] = []; var fm: i32 = 0;
    var names:     u8[>..] = []; ::list_dir(d, names);
    each_split(names, '\n') {
        if it.len > 0 && !ends_with(it, ".pub") && open_file.len == 0 {
            let m = sys::file_mode(str(d, "/", it));
            if m >= 0 && (m as i64) % 64 != 0 { open_file.append(it); fm = m; }
        }
    };
    if dm >= 0 && (dm as i64) % 64 != 0 {
        var o: u8[>..] = []; octal(dm, o);
        row(out, "FAIL", "keys", str(shown, "/keys can be opened by other users (mode ", o, "); run: chmod 700 ", shown, "/keys"));
    } else if open_file.len > 0 {
        var o: u8[>..] = []; octal(fm, o);
        row(out, "FAIL", "keys", str(shown, "/keys/", open_file, " can be read by other users (mode ", o, "); run: chmod 600 on it"));
    } else if pq::have_keys(cfg) { row(out, "ok", "keys", str("present in ", shown, "/keys, only you can read them; sessions are saved encrypted")); }
    else if forced { row(out, "ok", "keys", str(shown, "/keys holds no key pair yet; JGOOSE_ENCRYPT=1 creates it at the first save")); }
    else { row(out, "warn", "keys", str(shown, "/keys holds no key pair (kem.pub is missing): sessions are saved unencrypted; `jgoose keys init` creates keys")); }
}

// sys::system is never wrapped by the sandbox, so a blocked sandbox does not look like a missing program.
fn has_program(name: const u8[:]) -> bool { return sys::system(str("command -v ", name, " >/dev/null 2>&1")) == 0; }

// The optional Signal link. signal-cli is not started, so this does not say whether the link still works.
fn check_signal(cfg: const jc::Config&, out: u8[>..]&) {
    var d: u8[>..] = [];   // the same folder as sig::start
    if !::env("JGOOSE_SIGNAL_DIR", d) || d.len == 0 { d.clear(); d.append(cfg.home); d.append("/signal"); }
    var shown: u8[>..] = []; tilde(d, shown);
    let cli = has_program("signal-cli");
    let m = sys::file_mode(d);
    if !::is_dir(d) {
        if m >= 0 { row(out, "FAIL", "signal", str(shown, " is not a folder: Signal cannot be linked")); return; }
        var need: u8[>..] = [];
        if !cli { need.append("signal-cli"); }
        if !has_program("qrencode") { if need.len > 0 { need.append(" and "); } need.append("qrencode"); }
        row(out, "ok", "signal", str("not linked (optional; `jgoose signal link`", if need.len > 0 { " needs " } else { "" }, need, ")"));
        return;
    }
    if m >= 0 && (m as i64) % 64 != 0 {
        var o: u8[>..] = []; octal(m, o);
        row(out, "FAIL", "signal", str(shown, " can be opened by other users (mode ", o, "); run: chmod 700 ", shown));
        return;
    }
    // The mode does not name the owner: a private folder of another user looks the same, but cannot be used.
    // Opening the lock file in it also needs the search bit, so the owner bits must be rwx.
    if sys::can_write(d) != 1 || (m >= 0 && (m as i64) / 64 != 7) {
        var o: u8[>..] = []; octal(m, o);
        row(out, "FAIL", "signal", str(shown, " must be readable, writable and searchable by you (mode ", o, ", or another owner): /signal on cannot connect; if it is yours, run: chmod 700 ", shown));
        return;
    }
    if !cli { row(out, "warn", "signal", "signal-cli is not installed: /signal on cannot connect"); return; }
    row(out, "ok", "signal", str("signal-cli found; only you can open ", shown, " (the link itself is not checked)"));
}

fn check_env(out: u8[>..]&) {
    let NAMES = ["JGOOSE_PROVIDER", "JGOOSE_MODEL", "JGOOSE_BASE_URL", "JGOOSE_HOME", "JGOOSE_SANDBOX", "JGOOSE_GUARD", "JGOOSE_BUDGET", "JGOOSE_ROUTER", "JGOOSE_CONTEXT_WINDOW", "JGOOSE_PQ_TLS", "JGOOSE_SIGNAL_DIR", "JGOOSE_SIGNAL_ACCOUNT", "JGOOSE_SIGNAL_OWNER", "JGOOSE_ENCRYPT", "JGOOSE_DEBUG_LOG", "ANTHROPIC_API_KEY", "OPENAI_API_KEY", "OPENROUTER_API_KEY"];
    var set: u8[>..] = [];
    for n in NAMES {
        var v: u8[>..] = [];
        if ::env(n, v) && v.len > 0 { if set.len > 0 { set.append(", "); } set.append(n); }
    }
    if set.len > 0 { row(out, "ok", "environment", str("set (values not shown): ", set)); }
    else { row(out, "ok", "environment", "no jgoose variable is set"); }
}

fn report(out: u8[>..]&) -> i32 {
    bad = 0;
    out.append(str("jgoose ", jc::VERSION, " doctor\n"));
    // read before the configuration is loaded: loading sets JGOOSE_SANDBOX for child processes
    var envrow: u8[>..] = [];
    check_env(envrow);
    var cfg = config::new_config(); var args = config::new_args(); var err: u8[>..] = [];
    let av = ["jgoose"];
    // A data directory inside the project stops every other command: said here, and nothing of it is read or checked.
    var inside: u8[>..] = [];
    if config::home_in_project(inside) {
        var e: u8[>..] = []; tilde(inside, e);
        row(out, "FAIL", "home", e);
    } else if !config::load_from(cfg, args, av, err) {
        var e: u8[>..] = []; tilde(err, e);
        row(out, "FAIL", "config", e);
    } else {
        var url: u8[>..] = []; dbglog::clean_url(cfg.base_url, url);
        row(out, "ok", "config", str("provider ", config::provider_label(cfg), ", model ", cfg.model, ", endpoint ", url));
        if cfg.provider == "local" { row(out, "ok", "API key", "not needed for a local model"); }
        else if cfg.provider == "claude" { row(out, "ok", "API key", "not needed: the Claude CLI signs in itself"); }
        else if oauth::supported(cfg.provider) { row(out, "ok", "API key", "not needed: this provider signs in with /login"); }
        else if cfg.api_key.len > 0 { row(out, "ok", "API key", str("set (", cfg.api_key.len, " characters, not shown)")); }
        else { row(out, "FAIL", "API key", str("not set: export ", key_name(cfg.provider), "=...")); }
    }
    check_tls(out);
    check_sandbox(cfg, out);
    if cfg.home.len > 0 { check_home(cfg, out); check_keys(cfg, out); check_signal(cfg, out); }
    out.append(envrow);
    if bad == 0 { out.append("no problems found\n"); }
    else { out.append(str(bad)); out.append(if bad == 1 { " problem found\n" } else { " problems found\n" }); }
    return if bad == 0 { 0 } else { 1 };
}

// -1 when the command line is not `jgoose doctor`
fn cli() -> i32 {
    let a = ::args();
    guard a.len >= 2 && a[1] == "doctor" else { return -1; }
    var out: u8[>..] = [];
    let rc = report(out);
    ::write_stdout(out); ::flush_stdout();
    return rc;
}
