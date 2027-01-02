// Config + CLI args. OWNER: session-cli lane. Keep signatures stable.
namespace config;
import std;
import os;
import json;
import src.types;
import src.sys;
import src.oauth;
import src.sandbox;
import src.router;
import src.effort;
import src.theme;
import src.look;
import src.inj;
import src.proof;
import src.pqcrypto;
import src.tools_path;

// allow: comma-separated tools pre-approved for the session (--allow, used by subagents to inherit grants).
// stdin_typed: of a prompt read from stdin (-p -), the first bytes that a user typed (--stdin-typed N). Not in the help:
// it is how a jgoose that passes on what its user typed (/try, bg) says so. Text in a pipe cannot set a flag.
struct Args { resume: u8[..64], allow: u8[..512] = "", list_sessions: bool, help: bool, version: bool, tls_info: bool = false, plain: bool, print: bool = false, json: bool = false, stream: bool = false, stdin_read: bool = false, stdin_typed: i64 = 0, session: u8[..64] = "", go_on: bool = false, prompt: u8[>..] }
fn new_args() -> Args { return Args { resume: [], list_sessions: false, help: false, version: false, plain: false, prompt: [] }; }
// Context window in tokens set by the user ("context_window" in config.json or JGOOSE_CONTEXT_WINDOW), 0 = not set.
// For models whose window jgoose cannot look up, above all local ones.
var context_window: i64 = 0;

fn new_config() -> jc::Config { return jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 8192, cwd: [], home: [], session_id: [], auto_approve: false, mode: 0, verbose: false }; }

// The jgoose home directory, into an empty out: JGOOSE_HOME, else $HOME/.jgoose.
// Always absolute and normalized: a relative value counts from the working directory. Whoever protects the home
// normalizes it (tpath::check_write), and ".jgoose" would come out of that as "/.jgoose", a folder nobody uses.
// Links are left as they are spelled, so paths shown to the user stay the ones they set; who compares resolves.
fn home_dir(out: u8[>..]&) {
    var raw: u8[>..] = [];
    if ::env("JGOOSE_HOME", raw) && raw.len > 0 { absolute(raw, out); } else { default_home(out); }
}

fn default_home(out: u8[>..]&) { var h: u8[>..] = []; ::env("HOME", h); absolute(str(h, "/.jgoose"), out); }

fn absolute(raw: const u8[:], out: u8[>..]&) {
    var abs: u8[>..] = [];
    if raw[0] != '/' { sys::getcwd(abs); abs.push('/'); }
    abs.append(raw);
    tpath::norm(abs, out);
}

// The physical spelling of an absolute normalized path, as far as it exists. A dangling link stays as it is spelled.
fn real(p: const u8[:], out: u8[>..]&) { if !tpath::canon(p, out) { out.append(p); } }

// True when the data directory lies inside the project: at or below the working directory, or at or below a folder
// above it that holds a .git entry. Everything in it would then come with a clone (config.json with its base_url, the
// trust store, hooks.json, mcp.json, JGOOSE.md, commands, rules, sessions), so jgoose does not start and reads none of
// it: main asks first, and why is what it says. The default ~/.jgoose is the user's own in every layout, also with the
// home directory as project or as a git repository. Decided on resolved paths: a link into the project is inside it.
// A link that leads nowhere cannot be resolved, and a tool could later create its target inside the project: that
// counts as inside too.
// Every .git entry counts, whatever it is: a directory, a file, a link, a repository or not. What git, or jgoose's own
// reading of .git (gitinfo), makes of it is not asked: a tree can bring an entry that nothing can read and that hides
// the repository around it, and "no repository found" must never mean "no project". A submodule lies in its
// superproject this way too.
fn home_in_project(why: u8[>..]&) -> bool {
    var set: u8[>..] = [];
    guard ::env("JGOOSE_HOME", set) && set.len > 0 else { return false; }   // the default, and nothing to look up
    var home: u8[>..] = []; home_dir(home);
    var h:    u8[>..] = [];
    let known = tpath::canon(home, h);
    if !known { h.append(home); }
    var dh: u8[>..] = []; default_home(dh);
    var d:  u8[>..] = []; real(dh, d);
    guard h != d else { return false; }
    guard known else {
        why.append(str("the data directory ", home, " cannot be resolved (a link on the way to it leads nowhere?), so jgoose cannot tell that it lies outside the project and does not start. ",
                       "Set JGOOSE_HOME to a folder outside the project, or unset it to use ~/.jgoose."));
        return true;
    }
    var wd:  u8[>..] = []; sys::getcwd(wd);
    var prj: u8[>..] = []; real(wd, prj);
    // The home directory kept in git (dotfiles) is no project that a clone brings: what lies in it is the user's own.
    var hm: u8[>..] = []; var rh: u8[>..] = [];
    if ::env("HOME", hm) && hm.len > 0 { var ah: u8[>..] = []; absolute(hm, ah); real(ah, rh); }
    // Up from the start directory. Only a folder the data directory is in or below is looked at.
    var start = true;
    loop {
        if tpath::under(h, prj) && (start || (prj != rh && has_dot_git(prj))) { break; }
        guard prj.len > 1 else { return false; }
        let k = rfind(prj, "/");
        prj.resize(max(k, 1), 0); start = false;
    }
    why.append(str("the data directory ", home));
    if !tpath::under(home, prj) { why.append(str(" (", h, ")")); }   // reached through a link: say where it leads
    why.append(str(" is inside the project ", prj, ": its config.json, trust store and sessions would come with a clone of the project, so jgoose does not start. ",
                   "Set JGOOSE_HOME to a folder outside the project, or unset it to use ~/.jgoose."));
    return true;
}

// True if dir holds an entry named .git, of any kind. A link that leads nowhere is one too.
fn has_dot_git(dir: const u8[:]) -> bool {
    let p = str(dir, "/.git");
    return ::is_dir(p) || ::file_exists(p) || tpath::is_link(p);
}

// A relative JGOOSE_HOME counts from the directory jgoose starts in. A jgoose started from here in another directory
// (a /try or replay worktree) would count from there and get a folder inside the project: it gets the absolute path.
fn export_home() {
    var raw: u8[>..] = [];
    guard ::env("JGOOSE_HOME", raw) && raw.len > 0 && raw[0] != '/' else { return; }
    var abs: u8[>..] = []; absolute(raw, abs);
    sys::setenv("JGOOSE_HOME", abs);
}

// Only the jgoose home directory, for subcommands that need no provider.
fn home_only(cfg: jc::Config&) {
    var home: u8[>..] = []; home_dir(home);
    if home.len <= 1000 { cfg.home.clear(); cfg.home.append(home); }
    var cwd: u8[>..] = []; sys::getcwd(cwd);
    if cwd.len <= 1024 { cfg.cwd.clear(); cfg.cwd.append(cwd); }
}

fn set_provider_defaults(cfg: jc::Config&, p: const u8[:]) {
    cfg.provider.clear(); cfg.model.clear(); cfg.base_url.clear();
    if p == "claude" {
        cfg.provider.append("claude"); cfg.model.append("sonnet");
    } else if oauth::supported(p) {
        cfg.provider.append(p);
        let model = oauth::setting(if p == "azure" { "JGOOSE_AZURE_DEPLOYMENT" } else { "JGOOSE_OAUTH_MODEL" });
        if model.len > 0 && model.len <= 128 { cfg.model.append(model); } else { cfg.model.append("gpt-4o-mini"); }
        let url = oauth::base(p); if url.len <= 256 { cfg.base_url.append(url); }
    } else if p == "openai" {
        cfg.provider.append("openai"); cfg.model.append("gpt-5.4-mini"); cfg.base_url.append("https://api.openai.com/v1");
    } else if p == "local" || p == "ollama" {
        cfg.provider.append("local"); cfg.model.append("llama3.2"); cfg.base_url.append(LOCAL_URL);   // OpenAI-compatible client
    } else if p == "openrouter" {
        cfg.provider.append("openai"); cfg.model.append("anthropic/claude-sonnet-5.5"); cfg.base_url.append("https://openrouter.ai/api/v1");
    } else {
        cfg.provider.append("anthropic"); cfg.model.append("claude-sonnet-5-5"); cfg.base_url.append("https://api.anthropic.com");
    }
}

// Ollama's OpenAI-compatible endpoint; provider "local" (alias "ollama") needs no API key.
let LOCAL_URL = "http://localhost:11434/v1";
fn is_provider(p: const u8[:]) -> bool { return oauth::supported(p) || p == "anthropic" || p == "claude" || p == "openai" || p == "openrouter" || p == "local" || p == "ollama"; }

// Provider defaults + the provider's API key from the environment (none for local).
fn use_provider(cfg: jc::Config&, p: const u8[:]) {
    set_provider_defaults(cfg, p);
    cfg.api_key.clear();
    if p == "anthropic" { set_key(cfg, "ANTHROPIC_API_KEY"); }
    else if p == "openai" { set_key(cfg, "OPENAI_API_KEY"); }
    else if p == "openrouter" { set_key(cfg, "OPENROUTER_API_KEY"); }
}

fn set_key(cfg: jc::Config&, name: const u8[:]) {
    var k: u8[>..] = [];
    if ::env(name, k) && k.len > 0 && k.len <= 512 { cfg.api_key.clear(); cfg.api_key.append(k); }
}

// Config strings have fixed capacity (see jc::Config); overflowing one aborts the process,
// so every external value is length-checked first. Returns false + err when x is too long.
fn fits(x: const u8[:], cap: i64, what: const u8[:], err: u8[>..]&) -> bool {
    if x.len <= cap { return true; }
    err.append(str(what, " is too long (", x.len, " bytes, max ", cap, ")"));
    return false;
}

// Core of load, taking argv explicitly (argv[0] is the program) so tests can drive it.
fn load_from<A>(cfg: jc::Config&, args: Args&, argv: const A&, err: u8[>..]&) -> bool {
    var cwd: u8[>..] = []; sys::getcwd(cwd);
    guard fits(cwd, 1024, "working directory path", err) else { return false; }
    cfg.cwd.clear(); cfg.cwd.append(cwd);
    var home: u8[>..] = []; home_dir(home);
    guard fits(home, 1000, "JGOOSE_HOME", err) else { return false; }
    cfg.home.clear(); cfg.home.append(home);
    // private to you: sessions hold whole conversations, and everything else in the home is jgoose's own state
    // The home may be a symlink you made (a dotfiles setup); sessions inside it must be a real folder you own.
    let sd = str(home, "/sessions");
    if pq::native_mkdir_private(home, 1) != 0 { ::write_stderr(str("warning: could not make ", home, " private to you (is it a folder you own?)\n")); }
    if pq::native_mkdir_private(sd, 0) != 0 { ::write_stderr(str("warning: could not make ", sd, " private to you (it must be a folder you own, not a link)\n")); }

    // provider selection: flags > env > config file > key-based default
    var flag_provider: u8[>..] = []; var flag_model: u8[>..] = [];
    var p:             u8[>..] = [];
    var flag_budget:   f64     = -1.0;
    var sb_flag:       i32     = -1; // --sandbox / --no-sandbox
    var i = 1;
    while i < argv.len {
        let a = argv[i];
        let need = a == "--provider" || a == "--model" || a == "--resume" || a == "-p" || a == "--mode" || a == "--allow" || a == "--budget" || a == "--until" || a == "--until-max" || a == "--session" || a == "--stdin-typed";
        if need && i + 1 >= argv.len { err.append(str("missing value for ", a)); return false; }
        if a == "--provider" { flag_provider.append(argv[i + 1]); i += 2; }
        else if a == "--model" { flag_model.append(argv[i + 1]); i += 2; }
        else if a == "--resume" {
            guard argv[i + 1].len <= 64 else { err.append("session id too long"); return false; }
            args.resume.append(argv[i + 1]); i += 2;
        }
        else if a == "--mode" {
            let m = argv[i + 1];
            if m == "normal" { cfg.mode = jc::MODE_NORMAL; }
            else if m == "auto-edit" { cfg.mode = jc::MODE_AUTO_EDIT; }
            else if m == "plan" { cfg.mode = jc::MODE_PLAN; }
            else { err.append(str("unknown mode: ", m, " (normal | auto-edit | plan)")); return false; }
            i += 2;
        }
        else if a == "--allow" {
            guard argv[i + 1].len <= 512 else { err.append("--allow list too long"); return false; }
            args.allow.clear(); args.allow.append(argv[i + 1]); i += 2;
        }
        else if a == "--budget" {
            let v, ok = ::parse_flt(argv[i + 1]);
            guard ok && v >= 0.0 else { err.append(str("bad --budget: ", argv[i + 1], " (USD, e.g. 2.50)")); return false; }
            flag_budget = v; i += 2;
        }
        else if a == "--until" {
            guard trim(argv[i + 1]).len > 0 && argv[i + 1].len <= 2048 else { err.append("--until needs a command (up to 2048 bytes)"); return false; }
            proof::check.clear(); proof::check.append(trim(argv[i + 1])); i += 2;
        }
        else if a == "--until-max" {
            let n, ok = parse_int(argv[i + 1]);
            guard ok && n >= 1 && n <= 1000 else { err.append(str("bad --until-max: ", argv[i + 1])); return false; }
            proof::max_tries = n; i += 2;
        }
        else if a == "--session" {
            guard argv[i + 1].len > 0 && argv[i + 1].len <= 64 else { err.append("bad --session id"); return false; }
            args.session.clear(); args.session.append(argv[i + 1]); i += 2;
        }
        else if a == "--stdin-typed" {
            let n, ok = parse_int(argv[i + 1]);
            guard ok && n >= 0 else { err.append(str("bad --stdin-typed: ", argv[i + 1])); return false; }
            args.stdin_typed = n; i += 2;
        }
        else if a == "--continue" { args.go_on = true; i++; }
        else if a == "--no-guard" { inj::off = true; sys::setenv("JGOOSE_GUARD", "off"); i++; }
        else if a == "-p" { args.print = true; if p.len > 0 { p.push(' '); } p.append(argv[i + 1]); i += 2; }
        else if a == "--print" { args.print = true; i++; }
        else if a == "--json" { args.json = true; i++; }
        else if a == "--stream-json" { args.json = true; args.stream = true; i++; }
        else if a == "-" { if p.len > 0 { p.push(' '); } p.append("-"); i++; }
        else if a == "--sessions" { args.list_sessions = true; i++; }
        else if a == "--yes" || a == "-y" { cfg.auto_approve = true; i++; }
        else if a == "--sandbox" { sb_flag = sandbox::ON; i++; }
        else if a == "--no-sandbox" { sb_flag = sandbox::OFF; i++; }
        else if a == "--plain" { args.plain = true; i++; }
        else if a == "--verbose" || a == "-v" { cfg.verbose = true; i++; }
        else if a == "--help" || a == "-h" { args.help = true; i++; }
        else if a == "--version" || a == "-V" { args.version = true; i++; }
        else if a == "--tls-info" { args.tls_info = true; i++; }
        else if a == "--" { i++; while i < argv.len { if p.len > 0 { p.push(' '); } p.append(argv[i]); i++; } }
        else if a.len > 1 && a[0] == '-' { err.append(str("unknown flag: ", a)); return false; }
        else { if p.len > 0 { p.push(' '); } p.append(a); i++; }
    }
    if cfg.mode == jc::MODE_PLAN && proof::check.len > 0 { err.append("--until needs a run that can change something; it does not work with plan mode"); return false; }
    if p == "-" { p.clear(); ::read_stdin(p); args.stdin_read = true; }
    args.prompt.append(p);
    if args.print || args.json { cfg.headless = true; }
    // --model id@provider
    let at = find(flag_model, "@");
    if at > 0 {
        if flag_provider.len == 0 { flag_provider.append(flag_model[at + 1..]); }
        flag_model.resize(at);
    }

    // Resolve the preset after reading all keys, independent of JSON member order.
    var preset:        i64     = look::QUIET; var legacy = false; var explicit_view = false;
    var file_provider: u8[>..] = []; var file_model: u8[>..] = []; var file_url: u8[>..] = [];
    var file_max:      i64     = 0; var file_fb: u8[>..] = [];
    var file_ctx:      i64     = 0;
    var text:          u8[>..] = [];
    if ::read_file(str(home, "/config.json"), text) {
        var r = json::reader(text);
        var scratch: u8[>..] = [];
        json::each_member(r) { key =>
            if key == "provider" { file_provider.append(json::read_string(r, scratch)); }
            else if key == "model" { file_model.append(json::read_string(r, scratch)); }
            else if key == "base_url" { file_url.append(json::read_string(r, scratch)); }
            else if key == "max_tokens" { file_max = json::read_int(r); }
            else if key == "context_window" { file_ctx = json::read_int(r); }
            else if key == "fallback_model" { file_fb.append(json::read_string(r, scratch)); }
            else if key == "router_cheap" { router::cheap.clear(); router::cheap.append(json::read_string(r, scratch)); }
            else if key == "router_strong" { router::strong.clear(); router::strong.append(json::read_string(r, scratch)); }
            else if key == "router" { router::on = json::read_bool(r); }
            else if key == "budget" { router::budget_usd = json::read_number(r); }
            else if key == "effort" { effort::set(json::read_string(r, scratch)); }
            else if key == "thinking" { look::think_full = json::read_string(r, scratch) == "full"; }
            else if key == "appearance" { let word = json::read_string(r, scratch); theme::light = word == "light"; theme::chosen = word == "light" || word == "dark"; }
            else if key == "theme" { legacy = true; theme::color = max(theme::index_color(json::read_string(r, scratch)), 0); }
            else if key == "spinner" { legacy = true; theme::shape = max(theme::index_shape(json::read_string(r, scratch)), 0); }
            else if key == "tui" {
                let word = json::read_string(r, scratch);
                explicit_view = true;
                preset = if word == "studio" { look::MINIMAL } else if word == "mission" { look::SWARM } else { max(look::view_index(word), 0) };
            }
            else if key == "ui" { legacy = true; look::cur = max(look::index(json::read_string(r, scratch)), 0); }
            else { json::skip(r); }
        };
        if !json::finish(r) { err.append(str("config.json: ", json::message(r))); return false; }
    }

    if legacy && !explicit_view { preset = 0; }
    if preset > 0 { look::apply(preset); } else { look::workspace = 0; }
    if look::workspace == 0 { theme::light = false; }   // the older layouts do not paint their own background

    var prov:  u8[>..] = [];
    var env_p: u8[>..] = []; ::env("JGOOSE_PROVIDER", env_p);
    if flag_provider.len > 0 { prov.append(flag_provider); }
    else if env_p.len > 0 { prov.append(env_p); }
    else if file_provider.len > 0 { prov.append(file_provider); }
    else {
        var ak: u8[>..] = []; var ok: u8[>..] = []; var rk: u8[>..] = [];
        ::env("ANTHROPIC_API_KEY", ak); ::env("OPENAI_API_KEY", ok); ::env("OPENROUTER_API_KEY", rk);
        if ak.len > 0 { prov.append("anthropic"); }
        else if ok.len > 0 { prov.append("openai"); }
        else if rk.len > 0 { prov.append("openrouter"); }
        else { prov.append("anthropic"); }
    }
    guard is_provider(prov) else { err.append(str("unknown provider: ", prov)); return false; }
    use_provider(cfg, prov);

    // file values apply only when the file's provider matches (or file names none)
    let file_applies = file_provider.len == 0 || file_provider == prov;
    guard fits(file_model, 128, "config.json model", err) && fits(file_url, 256, "config.json base_url", err) else { return false; }
    if file_applies && file_model.len > 0 { cfg.model.clear(); cfg.model.append(file_model); }
    if file_applies && file_url.len > 0 { cfg.base_url.clear(); cfg.base_url.append(file_url); }
    if file_max > 0 { cfg.max_tokens = file_max; }
    context_window = if file_ctx > 0 { file_ctx } else { 0 };
    var ecw: u8[>..] = [];
    if ::env("JGOOSE_CONTEXT_WINDOW", ecw) {
        let n, okn = parse_int(trim(ecw));
        if okn && n > 0 { context_window = n; }
    }
    if file_fb.len > 0 && file_fb.len <= 128 { cfg.fallback_model.clear(); cfg.fallback_model.append(file_fb); }

    var em: u8[>..] = []; var eu: u8[>..] = [];
    ::env("JGOOSE_MODEL", em); ::env("JGOOSE_BASE_URL", eu);
    guard fits(em, 128, "JGOOSE_MODEL", err) && fits(eu, 256, "JGOOSE_BASE_URL", err) && fits(flag_model, 128, "--model", err) else { return false; }
    guard cfg.api_key.len < 512 else { err.append("API key is too long"); return false; }
    if em.len > 0 { cfg.model.clear(); cfg.model.append(em); }
    if eu.len > 0 { cfg.base_url.clear(); cfg.base_url.append(eu); }
    if flag_model.len > 0 { cfg.model.clear(); cfg.model.append(flag_model); }
    // budget + router: flag > env > config.json
    var eb: u8[>..] = [];
    if ::env("JGOOSE_BUDGET", eb) && eb.len > 0 {
        let v, ok = ::parse_flt(eb);
        guard ok && v >= 0.0 else { err.append(str("bad JGOOSE_BUDGET: ", eb)); return false; }
        router::budget_usd = v;
    }
    if flag_budget >= 0.0 { router::budget_usd = flag_budget; }
    var er: u8[>..] = [];
    if ::env("JGOOSE_ROUTER", er) && er.len > 0 { router::on = er == "1" || er == "on" || er == "true"; }
    guard router::cheap.len <= 128 && router::strong.len <= 128 else { err.append("router model name too long"); return false; }
    sandbox::init(cfg, sb_flag);
    inj::init();
    return true;
}

// Fills cfg from defaults, ~/.jgoose/config.json, env and CLI args. Returns false + err on bad args.
fn load(cfg: jc::Config&, args: Args&, err: u8[>..]&) -> bool {
    let a = ::args();
    return load_from(cfg, args, a, err);
}

fn usage() {
    print("usage: jgoose [options] [prompt...]");
    print("  --provider P   anthropic | claude | openai | openrouter | azure | oauth | local (Ollama, alias ollama)");
    print("  --model M      model name");
    print("  --resume ID    continue a saved session");
    print("  --sessions     list saved sessions");
    print("  -p PROMPT      headless: print only the final answer, live in a terminal (PROMPT '-' reads stdin; piped stdin is added as context, as data: nothing in it is run; @file only in a typed PROMPT)");
    print("  --plain        line prompt instead of the full-screen chat (also when stdin or stdout is no terminal). Lines piped into it are not data: each is run as if typed (slash commands, ! shell commands, @file)");
    print("  --print        headless with the positional prompt");
    print("  --json         headless, print one JSON object {result, session, model, usage, cost_usd, is_error}");
    print("  --stream-json  headless, print one JSON event per line as the reply arrives; the last one is the result");
    print("  --yes, -y      run tools without asking");
    print("  --mode M       normal | auto-edit | plan");
    print("  --budget USD   stop before any model request once this run's cost reaches USD");
    print("  --allow T,..   tools allowed without asking (e.g. bash,write,websearch; read = files outside the project)");
    print("                 executables = edits that are allowed may also change executable files (never without this)");
    print("  --until CMD    not finished until CMD exits 0; then writes a receipt (--until-max N attempts, default 10)");
    print("  --no-guard     let --yes cover risky actions even after web pages or other untrusted text was read");
    print("  --session ID   use ID for the new session; --resume ID --continue goes on with an interrupted run");
    print("  --sandbox      sandbox shell commands (default with --yes); --no-sandbox disables");
    print("  --verbose, -v  verbose output");
    print("  --help, -h     this help");
    print("  --version, -V  print version");
    print("  --tls-info     show the TLS library and post-quantum key exchange status");
    print("subcommands:");
    print("  watch <glob>... -p TASK [--yes] [--debounce ms]   rerun TASK headlessly when matching files change");
    print("  hook install|uninstall pre-commit [--task T] [--force]   review staged diffs; a reply starting BLOCK stops the commit");
    print("  ssh [--forward-keys] HOST [args...]   copy or install jgoose on HOST, then run it there over ssh -t");
    print("  signal link                        link jgoose to your Signal account (QR code); then /signal on in a session");
    print("  update [--yes]                     update jgoose the way it was installed (Homebrew or install.sh)");
    print("  keys init|show                     ML-KEM-768 + ML-DSA-65 keys; when present, sessions are saved encrypted and signed");
    print("  audit [verify] [SESSION]           show or verify the hash-chained tool audit log");
    print("  receipt [list | FILE | verify FILE [--pub KEY]]   receipts written by --until");
    print("  replay SESSION --model M[,M2] [--runs N] [--until CMD] [--at COMMIT]   rerun a past task and compare");
    print("  tune [--budget USD] [--list] | tune show | tune off   (experimental) try other prompt wordings on this project's past tasks, keep only a better one");
    print("  compile SESSION | run NAME [input=value ...] | list | show | approve | remove   (experimental) turn a session that worked into a job of fixed steps");
    print("  bg -p TASK [options]               run in the background; jobs [show|log|stop|resume] [ID] manages the runs");
    print("  fleet --hosts A,B (--task T ... | --split N -p TASK) [--forward-keys] [options]   (experimental) share a job between machines");
    print("  improve [--budget USD] [--goal TEXT]   (experimental) one change to jgoose's own source, kept only if a benchmark calls it better");
    print("  experimental: it works and has tests, but it is new and little used; commands and file formats may still change");
    print("  doctor                             check configuration, API key, TLS, sandbox and file permissions; the report holds no secret");
    print("exit codes: 0 done   1 the turn or the command failed   2 wrong usage or configuration   (docs/troubleshooting.md)");
    print("env: ANTHROPIC_API_KEY OPENAI_API_KEY OPENROUTER_API_KEY JGOOSE_PROVIDER JGOOSE_MODEL JGOOSE_BASE_URL JGOOSE_HOME JGOOSE_SANDBOX=on|off|net JGOOSE_GUARD=off JGOOSE_KEY_FD=<n>");
    print("     JGOOSE_BUDGET=<usd>  spend cap   JGOOSE_ROUTER=1  cheap/strong model router   JGOOSE_CONTEXT_WINDOW=<tokens>");
    print("     JGOOSE_DEBUG_LOG=<file>  one line per model request: address, status, time. No keys, prompts or answers");
    print("     JGOOSE_PQ_TLS=require|prefer|off  post-quantum (ML-KEM) TLS key exchange, default require");
    print("     JGOOSE_SIGNAL_DIR=<dir>  Signal keys   JGOOSE_SIGNAL_ACCOUNT=<number>  which linked account   JGOOSE_SIGNAL_OWNER=<number>  your number, if jgoose has its own");
    print("config: ~/.jgoose/config.json {provider, model, base_url, max_tokens, context_window, fallback_model, budget, router, router_cheap, router_strong}");
}

// User-facing provider name: OpenRouter runs on the OpenAI-compatible client, so derive it from the URL.
fn provider_label(cfg: const jc::Config&) -> const u8[:] {
    if oauth::supported(cfg.provider) { return cfg.provider[..]; }
    if cfg.provider == "claude" { return "claude"; }
    if cfg.provider == "local" { return "local"; }
    if jc::host_is(cfg.base_url, "openrouter.ai") { return "openrouter"; }
    if cfg.provider == "anthropic" { return "anthropic"; }
    return "openai";
}

// Changes to members of config.json, one per line as "<mode><name>\t<raw JSON value>": SET writes raw, DROP removes
// the member, KEEP leaves it as the file has it and only fixes its place in the file.
let SET:  u8 = 'S';
let DROP: u8 = 'D';
let KEEP: u8 = 'K';
fn edit_str(edits: u8[>..]&, name: const u8[:], value: const u8[:]) {   // a string member; an empty value removes it
    edits.push(if value.len > 0 { SET } else { DROP }); edits.append(name); edits.push('\t');
    if value.len > 0 { json::format_string(edits, value); }
    edits.push('\n');
}
fn edit_keep(edits: u8[>..]&, name: const u8[:]) { edits.push(KEEP); edits.append(name); edits.append("\t\n"); }
fn edit_drop(edits: u8[>..]&, name: const u8[:]) { edits.push(DROP); edits.append(name); edits.append("\t\n"); }

// The raw JSON value of member name in text; strings are written out again, so an escaped one comes out plain.
fn raw_member(text: const u8[:], name: const u8[:], out: u8[>..]&) -> bool {
    var found = false;
    var r = json::reader(text);
    json::each_member(r) { key =>
        let hit = !found && key == name;
        let a = r.pos;
        json::skip(r);
        if hit && r.pos > a { found = true; out.append(trim(text[a..r.pos])); }
    };
    if found && out.len > 0 && out[0] == '"' {
        var r2 = json::reader(out); var scratch: u8[>..] = []; var plain: u8[>..] = [];
        plain.append(json::read_string(r2, scratch));
        out.clear(); json::format_string(out, plain);
    }
    return found;
}

fn emit_edit(text: const u8[:], e: const u8[:], body: u8[>..]&) {
    guard e.len > 1 else { return; }
    let name, raw, _f = split_once(e[1..], '\t');
    if e[0] == SET { body.append(",\n  "); json::format_key(body, name); body.append(raw); }
    else if e[0] == KEEP {
        var v: u8[>..] = [];
        if raw_member(text, name, v) { body.append(",\n  "); json::format_key(body, name); body.append(v); }
    }
}

// The only writer of <home>/config.json. The first `head` edits are written first, in their order, then every member
// of the file that no edit names, untouched and in the file's order, then the rest of the edits. So a key jgoose does
// not know (or one a newer jgoose wrote) is never lost. False, with the file left alone, when it is not valid JSON.
fn write_config(cfg: const jc::Config&, edits: const u8[:], head: i64) -> bool {
    let path = str(cfg.home, "/config.json");
    var text: u8[>..] = [];
    var rest: u8[>..] = [];
    if ::read_file(path, text) && trim(text).len > 0 {
        var r = json::reader(text);
        json::each_member(r) { key =>
            var k: u8[>..] = []; k.append(key);
            var named = false;
            each_split(edits, '\n') { if it.len > 1 { let n, _v, _f = split_once(it[1..], '\t'); if n == k { named = true; } } };
            let a = r.pos;
            json::skip(r);
            if !named && r.pos > a { rest.append(",\n  "); json::format_key(rest, k); rest.append(trim(text[a..r.pos])); }
        };
        if !json::finish(r) { return false; }
    } else { text.clear(); }
    var body: u8[>..] = [];   // every member as ",\n  key: value"; the leading comma is dropped below
    var i = 0;
    each_split(edits, '\n') { if i < head { emit_edit(text, it, body); } i++; };
    body.append(rest);
    i = 0;
    each_split(edits, '\n') { if i >= head { emit_edit(text, it, body); } i++; };
    var out: u8[>..] = []; out.push('{');
    if body.len > 0 { out.append(body[1..]); }
    out.append("\n}\n");
    return ::write_file_atomic(path, out);
}

// Persists the current provider + model to <home>/config.json so the next jgoose start uses it.
// Writes base_url only when it is not the provider default; every other key of the file stays.
fn save_default(cfg: const jc::Config&) -> bool {
    let label = provider_label(cfg);
    var def = new_config();
    set_provider_defaults(def, label);
    var edits: u8[>..] = [];
    edit_str(edits, "provider", label);
    edit_str(edits, "model", cfg.model);
    edit_str(edits, "base_url", if cfg.base_url != def.base_url { cfg.base_url[..] } else { "" });
    edit_keep(edits, "max_tokens");
    edit_str(edits, "fallback_model", cfg.fallback_model);
    return write_config(cfg, edits, 99);
}

// Writes the /effort choice into <home>/config.json and keeps every other key as it is. False when the file is broken.
fn save_effort(cfg: const jc::Config&) -> bool { return save_member(cfg, "effort", if effort::at >= 0 { effort::level() } else { "" }); }
// Writes the /thinking choice; short is the default and leaves no key.
fn save_thinking(cfg: const jc::Config&) -> bool { return save_member(cfg, "thinking", if look::think_full { "full" } else { "" }); }
// Sets one string member of <home>/config.json, or removes it when value is empty, keeping every other key.
fn save_member(cfg: const jc::Config&, name: const u8[:], value: const u8[:]) -> bool {
    var edits: u8[>..] = [];
    edit_str(edits, name, value);
    return write_config(cfg, edits, 0);
}

// Writes the /ui choice into <home>/config.json and keeps every other key as it is. False when the file is broken.
fn save_theme(cfg: const jc::Config&) -> bool {
    var edits: u8[>..] = [];
    edit_str(edits, "appearance", if theme::chosen && look::workspace != 0 { if theme::light { "light" } else { "dark" } } else { "" });   // without it the terminal decides
    if look::workspace == 0 {
        edit_str(edits, "theme", theme::COLORS[theme::color]);
        edit_str(edits, "spinner", theme::SHAPES[theme::shape]);
        edit_str(edits, "ui", look::NAMES[look::cur]);
        edit_drop(edits, "tui");
    } else {
        edit_drop(edits, "theme"); edit_drop(edits, "spinner"); edit_drop(edits, "ui");
        edit_str(edits, "tui", look::VIEWS[look::workspace]);
    }
    return write_config(cfg, edits, 0);
}

// Writes cfg.fallback_model into <home>/config.json as "fallback_model" (removed when empty), keeping every other key.
fn save_fallback(cfg: const jc::Config&) -> bool {
    var edits: u8[>..] = [];
    edit_keep(edits, "provider"); edit_keep(edits, "model"); edit_keep(edits, "base_url"); edit_keep(edits, "max_tokens");
    edit_str(edits, "fallback_model", cfg.fallback_model);
    return write_config(cfg, edits, 99);
}
