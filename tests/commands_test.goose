import std;
import os;
import src.types;
import src.config;
import src.session;
import src.commands;
import src.sys;
import src.shed;
import src.commands_custom;
import src.provider;

fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); exit(1); } print("ok   ", what); }

fn umsg(role: u8, text: const u8[:]) -> jc::Msg {
    var bs: jc::Block[>..] = [];
    bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: text });
    return jc::Msg { role: role, blocks: copy(bs) };
}

fn run(cfg: jc::Config&, h: jc::Msg[>..]&, u: jc::Usage&, line: const u8[:], p: u8[>..]&) -> i32 {
    p.clear(); return commands::dispatch(cfg, h, u, line, p);
}

fn main() {
    var cfg = config::new_config();
    config::set_provider_defaults(cfg, "anthropic");
    let home = str("/tmp/jgoose-cmdtest-", ::time_ns());
    ::make_dir(home); ::make_dir(str(home, "/sessions"));
    cfg.home.append(home); cfg.cwd.append("."); cfg.session_id.append("20260101-000000-aaaa");
    var h: jc::Msg[>..] = [];
    var u = jc::Usage { 12, 34 };
    var p: u8[>..] = [];

    check(run(cfg, h, u, "/quit", p) == commands::QUIT, "/quit");
    check(run(cfg, h, u, "/exit", p) == commands::QUIT, "/exit");
    check(run(cfg, h, u, "/help", p) == commands::NONE, "/help");
    check(run(cfg, h, u, "/help rewind", p) == commands::NONE, "/help rewind");
    check(run(cfg, h, u, "/help cloud", p) == commands::NONE, "/help cloud (unavailable)");
    check(run(cfg, h, u, "/version", p) == commands::NONE && run(cfg, h, u, "/id", p) == commands::NONE, "/version /id");
    check(run(cfg, h, u, "/info", p) == commands::NONE && run(cfg, h, u, "/context", p) == commands::NONE && run(cfg, h, u, "/usage", p) == commands::NONE, "/info /context /usage");
    check(run(cfg, h, u, "/auth", p) == commands::NONE && run(cfg, h, u, "/todos", p) == commands::NONE, "/auth /todos");
    check(run(cfg, h, u, "/git", p) == commands::NONE, "/git");
    check(run(cfg, h, u, "/cls", p) == commands::CLEAR_VIEW, "/cls");
    check(run(cfg, h, u, "/bogus", p) == commands::NONE && run(cfg, h, u, "/voice", p) == commands::NONE, "unknown + unavailable");
    check(run(cfg, h, u, "/effort", p) == commands::NONE && run(cfg, h, u, "/fast", p) == commands::NONE, "/effort /fast");

    // prompt templates
    check(run(cfg, h, u, "/commit", p) == commands::SEND && starts_with(p, "Make interactive, logical commits"), "/commit SEND");
    check(run(cfg, h, u, "/commit-push", p) == commands::SEND && find(p, "git push -u") >= 0, "/commit-push");
    check(run(cfg, h, u, "/merge", p) == commands::SEND && starts_with(p, "Merge the current Git branch"), "/merge");
    check(run(cfg, h, u, "/plan add caching", p) == commands::SEND && find(p, "Goal: add caching") >= 0, "/plan goal");
    check(run(cfg, h, u, "/improve tests", p) == commands::SEND && find(p, "Focus area: tests") >= 0, "/improve focus");
    check(run(cfg, h, u, "/refactor", p) == commands::SEND && find(p, "Focus area") < 0, "/refactor no focus");
    check(run(cfg, h, u, "/orchestrate add a CSV exporter", p) == commands::SEND && find(p, "Task: add a CSV exporter") >= 0 && find(p, "`subagent`") >= 0, "/orchestrate sends the coordinator prompt");
    check(run(cfg, h, u, "/orchestrate add a CSV exporter", p) == commands::SEND && find(p, "up to 64 tasks; 12 run at once by default") >= 0 && find(p, "1-6 tasks") < 0, "/orchestrate states the subagent limits");
    {   // /shed: what the model must not decide is checked before it is asked
        let repo = str(home, "/repo"); var o: u8[>..] = []; var why: u8[>..] = [];
        ::make_dir(repo);
        check(!shed::ready(repo, "left-pad", why) && find(why, "needs a git repository") >= 0, "/shed needs git");
        sys::run("git init -q . && echo a > a && git add a && git -c user.name=t -c user.email=t@t commit -qm a", repo, 10000, o);
        why.clear(); check(shed::ready(repo, "left-pad", why), "/shed starts on a clean repo");
        ::write_file(str(repo, "/new"), "x"); why.clear(); check(shed::ready(repo, "@scope/left-pad", why), "/shed ignores untracked files");
        ::write_file(str(repo, "/a"), "b"); why.clear(); check(!shed::ready(repo, "left-pad", why) && find(why, "clean worktree") >= 0, "/shed refuses uncommitted changes");
        for d in ["rustls", "openssl-sys", "ring", "@noble/curves", "node-forge", "RSA", "crypto-js", "ml-kem", "jsonwebtoken", "aes-gcm", "PyNaCl", "libssh2", "curl", "libcurl", "openssl", "bcrypt", "paramiko", "libsodium", "tweetnacl", "mbedtls", "wolfssl", "boringssl", "cryptography", "PyJWT", "node-rsa", "scrypt", "gnutls", "oqs-provider"] { check(shed::is_crypto(d), str("/shed refuses ", d)); }
        for d in ["left-pad", "string-builder", "lodash", "itertools", "macro_rules", "caesar"] { check(!shed::is_crypto(d), str("/shed allows ", d)); }
        for d in ["a b", "x;rm", "$(x)", "-rf", "a\nb"] { check(!shed::valid_name(d), "/shed takes only a package name"); }
        check(run(cfg, h, u, "/shed", p) == commands::NONE && p.len == 0 && run(cfg, h, u, "/shed rustls", p) == commands::NONE && p.len == 0, "/shed without a name or for TLS sends nothing");
        var sp: u8[>..] = []; shed::prompt("left-pad", sp);
        check(find(sp, "`left-pad`") >= 0 && find(sp, "Do not commit") >= 0, "/shed prompt");
    }
    check(run(cfg, h, u, "/orchestrate", p) == commands::NONE && p.len == 0, "/orchestrate without a task shows usage");
    check(run(cfg, h, u, "/review", p) == commands::SEND && run(cfg, h, u, "/fix", p) == commands::SEND, "/review /fix");
    check(run(cfg, h, u, "/review src/tui.goose", p) == commands::SEND && starts_with(p, "Review the current") && find(p, "added this to the command: src/tui.goose") >= 0, "/review passes its text on");
    check(run(cfg, h, u, "/commit only the docs", p) == commands::SEND && starts_with(p, "Make interactive") && find(p, "added this to the command: only the docs") >= 0, "/commit passes its text on");
    check(run(cfg, h, u, "/commit-push only the docs", p) == commands::SEND && find(p, "never force-push") >= 0 && find(p, "added this to the command: only the docs") >= 0, "/commit-push passes its text on");
    check(run(cfg, h, u, "/fix the build broke", p) == commands::SEND && starts_with(p, "The previous turn") && find(p, "added this to the command: the build broke") >= 0, "/fix passes its text on");
    check(run(cfg, h, u, "/review", p) == commands::SEND && find(p, "added this to the command") < 0, "/review without text adds nothing");
    check(run(cfg, h, u, "/commit", p) == commands::SEND && find(p, "added this to the command") < 0, "/commit without text adds nothing");
    check(run(cfg, h, u, "/commit-push", p) == commands::SEND && find(p, "added this to the command") < 0, "/commit-push without text adds nothing");
    check(run(cfg, h, u, "/fix", p) == commands::SEND && find(p, "added this to the command") < 0, "/fix without text adds nothing");
    check(run(cfg, h, u, "/triage crashes", p) == commands::SEND && find(p, "Additional focus from the user: crashes") >= 0, "/triage focus");
    check(run(cfg, h, u, "/btw what is 2+2", p) == commands::SIDE && p == "what is 2+2", "/btw SIDE");
    check(run(cfg, h, u, "/btw", p) == commands::NONE, "/btw without question");

    // model
    run(cfg, h, u, "/model claude-opus-4-5", p);
    check(cfg.model == "claude-opus-4-5" && cfg.provider == "anthropic", "/model <name>");
    run(cfg, h, u, "/model openai/gpt-4o@openrouter", p);
    check(cfg.model == "openai/gpt-4o" && cfg.provider == "openai" && cfg.base_url == "https://openrouter.ai/api/v1", "/model name@openrouter");
    run(cfg, h, u, "/model x@nope", p);
    check(cfg.model == "openai/gpt-4o", "/model bad provider rejected");
    run(cfg, h, u, "/model claude-sonnet-4-5@anthropic", p);
    check(cfg.base_url == "https://api.anthropic.com", "/model back to anthropic");

    // aliases
    check(commands::alias_of("tui") == "ui" && commands::alias_of("themes") == "ui" && commands::alias_of("models") == "model", "aliases resolve");
    check(commands::alias_of("commit") == "commit" && commands::alias_of("bogus") == "bogus" && commands::alias_of("") == "", "other names are unchanged");
    check(commands::is_builtin("tui") && commands::is_builtin("themes") && commands::is_builtin("models") && !commands::is_builtin("bogus"), "aliases count as built-in");
    run(cfg, h, u, "/models claude-opus-4-5", p);
    check(cfg.model == "claude-opus-4-5" && cfg.provider == "anthropic", "/models <name> switches like /model");
    run(cfg, h, u, "/model claude-sonnet-4-5", p);
    check(run(cfg, h, u, "/tui", p) == commands::NONE && run(cfg, h, u, "/themes", p) == commands::NONE && p.len == 0, "/tui and /themes send nothing to the model");
    { var ho: u8[>..] = []; check(commands::long_help(commands::alias_of("themes"), ho) && starts_with(ho, "/ui ") && find(ho, "also /tui, /themes") >= 0, "/help themes shows /ui"); }

    // rewind
    h.push(umsg(jc::USER, "one")); h.push(umsg(jc::ASSISTANT, "r1"));
    h.push(umsg(jc::USER, "two")); h.push(umsg(jc::ASSISTANT, "r2"));
    h.push(umsg(jc::USER, "three")); h.push(umsg(jc::ASSISTANT, "r3"));
    check(run(cfg, h, u, "/rewind", p) == commands::NONE && h.len == 6, "/rewind lists");
    check(run(cfg, h, u, "/rewind 9", p) == commands::NONE && h.len == 6, "/rewind out of range");
    check(run(cfg, h, u, "/rewind 1", p) == commands::RELOAD_VIEW && h.len == 2, "/rewind 1 keeps first exchange");
    check(run(cfg, h, u, "/rewind undo", p) == commands::RELOAD_VIEW && h.len == 6, "/rewind undo restores");
    var last: u8[>..] = [];
    for m in h { for b in m.blocks { last.clear(); last.append(b.text); } }
    check(last == "r3", "undo order preserved");
    check(run(cfg, h, u, "/rewind undo", p) == commands::NONE, "second undo is a no-op");

    // rewind undo restores at the original position, after which newer messages follow
    {
        var h2: jc::Msg[>..] = [];
        h2.push(umsg(jc::USER, "a")); h2.push(umsg(jc::ASSISTANT, "ra"));
        h2.push(umsg(jc::USER, "b")); h2.push(umsg(jc::ASSISTANT, "rb"));
        run(cfg, h2, u, "/rewind 1", p);
        h2.push(umsg(jc::USER, "c")); h2.push(umsg(jc::ASSISTANT, "rc"));
        check(run(cfg, h2, u, "/rewind undo", p) == commands::RELOAD_VIEW, "undo after new messages");
        var order: u8[>..] = [];
        for m in h2 { for b in m.blocks { order.append(b.text); order.push(','); } }
        check(order == "a,ra,b,rb,c,rc,", str("undo restores in place: ", order));
        run(cfg, h2, u, "/rewind 1", p);
        commands::new_session(cfg);
        check(run(cfg, h2, u, "/rewind undo", p) == commands::NONE, "new session clears rewind buffer");
        cfg.session_id.clear(); cfg.session_id.append("20260101-000000-aaaa");
    }
    // custom command args
    {
        var o: u8[>..] = [];
        cmdx::substitute("$1|$2|$10|$11|$ARGUMENTS", "a b c d e f g h i j k", o);
        check(o == "a|b|j|k|a b c d e f g h i j k", str("multi-digit $N: ", o));
        o.clear(); cmdx::substitute("$12x $1", "p", o);
        check(o == "x p", str("missing $12 is empty: ", o));
    }
    // export path
    {
        var w: u8[>..] = [];
        check(cmdx::export_file(cfg, h, str(home, "/x/y/out.md"), w) && ::file_exists(str(home, "/x/y/out.md")), "export makes parent dirs");
        var hm: u8[>..] = []; ::env("HOME", hm);
        w.clear(); cfg.cwd.clear(); cfg.cwd.append(home);
        check(cmdx::export_file(cfg, h, "~foo.md", w) && w == str(home, "/~foo.md"), str("~foo literal: ", w));
        cfg.cwd.clear(); cfg.cwd.append(".");
    }
    // redaction
    {
        var r: u8[>..] = [];
        provider::redact("bad key sk-or-v1-abcdef0123456789 and Bearer abc.def-123 {\"api_key\": \"secret1\", \"x-api-key\":\"k2\"} x-api-key: hdr3 Authorization: Bearer tok4", r);
        check(find(r, "abcdef0123") < 0 && find(r, "abc.def") < 0 && find(r, "secret1") < 0 && find(r, "k2") < 0 && find(r, "hdr3") < 0 && find(r, "tok4") < 0, str("redact: ", r));
        check(find(r, "sk-***") >= 0 && find(r, "Bearer ***") >= 0, "redact keeps markers");
        r.clear(); provider::redact("task-1234567890 tokens: 5", r);
        check(r == "task-1234567890 tokens: 5", str("no false positive: ", r));
    }

    // save / rename / unsave
    check(run(cfg, h, u, "/save mylabel", p) == commands::NONE, "/save label");
    check(run(cfg, h, u, "/rename My Session", p) == commands::NONE, "/rename");
    var bj: u8[>..] = [];
    check(::read_file(str(home, "/bookmarks.json"), bj) && find(bj, "\"mylabel\"") >= 0 && find(bj, "\"My Session\"") >= 0, "bookmarks.json written");
    run(cfg, h, u, "/unsave", p);
    bj.clear(); ::read_file(str(home, "/bookmarks.json"), bj);
    check(find(bj, "\"saved\":false") >= 0 && find(bj, "\"My Session\"") >= 0, "/unsave keeps name");

    // resume (session saved by /save)
    let old_id = "20260101-000000-aaaa";
    check(run(cfg, h, u, "/clear", p) == commands::RELOAD_VIEW && h.len == 0 && cfg.session_id != old_id, "/clear");
    check(run(cfg, h, u, "/sessions", p) == commands::NONE && run(cfg, h, u, "/resume", p) == commands::NONE, "/sessions /resume list");
    check(run(cfg, h, u, "/resume nope", p) == commands::NONE && h.len == 0, "/resume missing");
    check(run(cfg, h, u, str("/resume ", old_id), p) == commands::RELOAD_VIEW && h.len == 6 && cfg.session_id == old_id, "/resume <id>");

    // config
    check(run(cfg, h, u, "/config", p) == commands::NONE, "/config");
    check(run(cfg, h, u, "/config init", p) == commands::NONE && ::file_exists(str(home, "/config.json")), "/config init writes file");
    check(run(cfg, h, u, "/config edit", p) == commands::NONE, "/config edit");

    var l: u8[>..] = []; commands::list(l);
    check(starts_with(l, "/help\t") && find(l, "/compact\t") >= 0, "list");
    print("ALL PASS");
}
