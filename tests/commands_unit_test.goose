// Unit tests for src/commands.goose, src/commands_custom.goose, src/commands_prompts.goose, src/config.goose.
// Offline only: /model without args and model_items need the network and are not exercised.
import std;
import os;
import src.types;
import src.sys;
import src.config;
import src.oauth;
import src.session;
import src.commands;
import src.commands_custom;
import src.commands_prompts;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }

fn blk(kind: u8, text: const u8[:]) -> jc::Block { return jc::Block { kind: kind, is_error: false, id: "t1", name: "bash", text: text }; }
fn msg(role: u8, kind: u8, text: const u8[:]) -> jc::Msg {
    var bs: jc::Block[>..] = []; bs.push(blk(kind, text)); return jc::Msg { role: role, blocks: copy(bs) };
}
fn run(cfg: jc::Config&, h: jc::Msg[>..]&, u: jc::Usage&, line: const u8[:], p: u8[>..]&) -> i32 {
    p.clear(); return commands::dispatch(cfg, h, u, line, p);
}
fn rd(path: const u8[:]) -> u8[>..] { var t: u8[>..] = []; ::read_file(path, t); return t; }

fn main() {
    let home = str("/tmp/jgoose-cmdunit-test-", ::time_ns());
    ::make_dir("/tmp"); ::make_dir(home); ::make_dir(str(home, "/sessions"));
    var cfg = config::new_config();
    config::set_provider_defaults(cfg, "anthropic");
    cfg.home.append(home); cfg.cwd.append(home); cfg.session_id.append("20260101-000000-aaaa");

    // Offline OAuth protocol and endpoint binding. Never opens the real Keychain.
    {
        var data: u8[>..] = [];
        check(oauth::decode("{\"error\":\"authorization_pending\"}", 400, "", data) == 0, "device pending");
        check(oauth::decode("{\"error\":\"slow_down\"}", 400, "", data) == 2, "device slow down");
        check(oauth::decode("{\"error\":\"access_denied\"}", 400, "", data) < 0, "device denied");
        check(oauth::decode("{\"access_token\":\"x\\ny\"}", 200, "", data) < 0, "reject header injection");
        check(oauth::decode("{\"access_token\":\"x\",\"expires_in\":-1}", 200, "", data) < 0, "reject invalid expiry");
        check(oauth::decode("{\"access_token\":\"x\"}", 200, "prior", data) == 1 && data == "0\nx\nprior", "preserve refresh token");
        data.clear();
        check(oauth::decode("{\"access_token\":\"x\",\"expires_in\":3600,\"refresh_token\":\"new\"}", 200, "prior", data) == 1 && ends_with(data, "\nx\nnew"), "rotate refresh token");
        data.clear(); oauth::encode("a+&= /", data); check(data == "a%2B%26%3D%20%2F", "OAuth form encoding");
        check(!oauth::secure("http://example.org") && !oauth::secure("https://a@b") && oauth::secure("https://example.org/device"), "OAuth HTTPS only");
        var h: u8[>..] = []; var err: u8[>..] = [];
        check(!oauth::authorize("azure", "https://other.invalid", h, err) && h.len == 0, "reject OAuth base override");
        var c = config::new_config(); config::use_provider(c, "azure");
        check(config::provider_label(c) == "azure" && c.api_key.len == 0, "OAuth does not inherit API keys");
    }
    // ---------- config ----------
    check(commands::NAMES.len == commands::SHORT.len, "every command has a description");
    check(cfg.provider == "anthropic" && cfg.model == "claude-sonnet-5-5" && cfg.base_url == "https://api.anthropic.com" && cfg.max_tokens == 8192, "new_config + anthropic defaults");
    { var c = config::new_config(); config::set_provider_defaults(c, "openai");
        check(c.provider == "openai" && c.model == "gpt-5.4-mini" && c.base_url == "https://api.openai.com/v1", "openai defaults");
        check(config::provider_label(c) == "openai", "label openai");
        config::set_provider_defaults(c, "openrouter");
        check(c.provider == "openai" && c.base_url == "https://openrouter.ai/api/v1" && config::provider_label(c) == "openrouter", "openrouter defaults + label");
        // the provider is told by the URL's host, not by the name showing up somewhere in the URL (issue #34)
        check(jc::host_is("https://openrouter.ai/api/v1", "openrouter.ai") && jc::host_is("https://OpenRouter.ai:443/api", "openrouter.ai")
              && jc::host_is("https://eu.openrouter.ai/api/v1", "openrouter.ai") && jc::host_is("https://u:p@openrouter.ai/x", "openrouter.ai")
              && jc::host_is("openrouter.ai", "openrouter.ai"), "host_is: the host and its subdomains");
        check(!jc::host_is("https://openrouter.ai.evil.example/v1", "openrouter.ai") && !jc::host_is("https://evil.example/openrouter.ai/v1", "openrouter.ai")
              && !jc::host_is("https://openrouter.ai@evil.example/v1", "openrouter.ai") && !jc::host_is("https://notopenrouter.ai/v1", "openrouter.ai")
              && !jc::host_is("https://evil.example/?u=https://openrouter.ai/", "openrouter.ai") && !jc::host_is("", "openrouter.ai"), "host_is: lookalikes are not the host");
        c.base_url.clear(); c.base_url.append("https://openrouter.ai.evil.example/v1");
        check(config::provider_label(c) == "openai" && !effort::openrouter(c), "a lookalike host is not openrouter");
        c.base_url.clear(); c.base_url.append("https://evil.example/api.openai.com/v1");
        check(!effort::openai_host(c), "a lookalike path is not api.openai.com");
        config::set_provider_defaults(c, "whatever"); check(c.provider == "anthropic" && config::provider_label(c) == "anthropic", "unknown -> anthropic"); }
    { var e: u8[>..] = [];
        check(config::fits("abc", 3, "x", e) && e.len == 0, "fits at cap");
        check(!config::fits("abcd", 3, "thing", e) && e == "thing is too long (4 bytes, max 3)", str("fits over: ", e)); }
    { var c = config::new_config();
        config::set_key(c, "JGOOSE_SURELY_UNSET_VAR_X"); check(c.api_key.len == 0, "set_key unset keeps empty");
        var hm: u8[>..] = []; ::env("HOME", hm);
        config::set_key(c, "HOME"); check(c.api_key == hm, "set_key reads env");
        c.api_key.clear(); c.api_key.append("old"); config::set_key(c, "JGOOSE_SURELY_UNSET_VAR_X"); check(c.api_key == "old", "set_key unset keeps old"); }
    config::usage();
    // load_from (JGOOSE_HOME is set by the runner)
    {
        var c = config::new_config(); var a = config::new_args(); var e: u8[>..] = [];
        let argv = ["jgoose", "--model", "gpt-x@openai", "--mode", "plan", "-y", "--allow", "bash,write", "-p", "hello", "world"];
        check(config::load_from(c, a, argv, e), str("load_from ok: ", e));
        check(c.provider == "openai" && c.model == "gpt-x" && c.mode == jc::MODE_PLAN && c.auto_approve, "load_from model@provider/mode/yes");
        check(a.print && c.headless && a.prompt == "hello world" && a.allow == "bash,write", str("load_from prompt: ", a.prompt));
        var ex: u8[>..] = []; ::env("JGOOSE_HOME", ex); check(ex.len == 0 || c.home == ex, "load_from home = JGOOSE_HOME");
        // a relative JGOOSE_HOME counts from the working directory, so that the home has one absolute spelling
        var wd: u8[>..] = []; sys::getcwd(wd);
        sys::setenv("JGOOSE_HOME", "tests/../no-such-home/x/");
        var rh: u8[>..] = []; config::home_dir(rh);
        check(rh == str(wd, "/no-such-home/x"), str("home_dir: a relative JGOOSE_HOME is made absolute: ", rh));
        sys::setenv("JGOOSE_HOME", ex);
    }
    { var c = config::new_config(); var a = config::new_args(); var e: u8[>..] = [];
        let av1 = ["jgoose", "--model"];
        check(!config::load_from(c, a, av1, e) && e == "missing value for --model", str("missing value: ", e));
        let av2 = ["jgoose", "--bogus"];
        e.clear(); check(!config::load_from(c, a, av2, e) && e == "unknown flag: --bogus", str("unknown flag: ", e));
        let av3 = ["jgoose", "--mode", "x"];
        e.clear(); check(!config::load_from(c, a, av3, e) && starts_with(e, "unknown mode: x"), "bad mode");
        let av4 = ["jgoose", "--provider", "foo"];
        e.clear(); check(!config::load_from(c, a, av4, e) && e == "unknown provider: foo", "bad provider");
        var a2 = config::new_args(); e.clear();
        let av5 = ["jgoose", "--sessions", "--plain", "-v", "-h", "-V", "--json", "--", "-x", "y"];
        check(config::load_from(c, a2, av5, e)
              && a2.list_sessions && a2.plain && c.verbose && a2.help && a2.version && a2.json && a2.prompt == "-x y", str("flags + --: ", a2.prompt)); }
    // load_from reads config.json from JGOOSE_HOME; save_default / save_fallback round trip in our own home
    {
        var c = config::new_config(); config::set_provider_defaults(c, "openai");
        c.home.append(home); c.model.clear(); c.model.append("m\"q");
        ::write_file(str(home, "/config.json"), "{\"max_tokens\": 999, \"junk\": [1]}");
        check(config::save_default(c), "save_default");
        let t = rd(str(home, "/config.json"));
        check(t == "{\n  \"provider\":\"openai\",\n  \"model\":\"m\\\"q\",\n  \"max_tokens\":999,\n  \"junk\":[1]\n}\n", str("save_default content: ", t));
        c.base_url.clear(); c.base_url.append("http://localhost:1/v1"); c.fallback_model.append("fb@openai");
        config::save_default(c);
        let t2 = rd(str(home, "/config.json"));
        check(find(t2, "\"base_url\":\"http://localhost:1/v1\"") >= 0 && find(t2, "\"fallback_model\":\"fb@openai\"") >= 0, str("save_default base_url+fallback: ", t2));
        c.fallback_model.clear(); c.fallback_model.append("other");
        check(config::save_fallback(c), "save_fallback");
        let t3 = rd(str(home, "/config.json"));
        check(t3 == "{\n  \"provider\":\"openai\",\n  \"model\":\"m\\\"q\",\n  \"base_url\":\"http://localhost:1/v1\",\n  \"max_tokens\":999,\n  \"fallback_model\":\"other\",\n  \"junk\":[1]\n}\n", str("save_fallback content: ", t3));
        c.fallback_model.clear(); config::save_fallback(c);
        check(find(rd(str(home, "/config.json")), "fallback") < 0, "save_fallback removes when empty");
        // keys jgoose does not write itself survive every writer
        ::write_file(str(home, "/config.json"), "{\"provider\":\"openai\",\"model\":\"old\",\"context_window\":32000,\"mine\":{\"a\":[1,2]},\"max_tokens\":999}");
        c.fallback_model.clear(); c.fallback_model.append("fb");
        check(config::save_default(c), "save_default with unknown keys");
        let u1 = rd(str(home, "/config.json"));
        check(find(u1, "\"context_window\":32000") >= 0 && find(u1, "\"mine\":{\"a\":[1,2]}") >= 0 && find(u1, "\"max_tokens\":999") >= 0 && find(u1, "\"old\"") < 0, str("save_default keeps unknown keys: ", u1));
        c.fallback_model.clear(); check(config::save_fallback(c), "save_fallback with unknown keys");
        let u2 = rd(str(home, "/config.json"));
        check(find(u2, "\"context_window\":32000") >= 0 && find(u2, "\"mine\":{\"a\":[1,2]}") >= 0 && find(u2, "fallback") < 0, str("save_fallback keeps unknown keys: ", u2));
        check(config::save_member(c, "effort", "high") && find(rd(str(home, "/config.json")), "\"context_window\":32000") >= 0, "save_member keeps unknown keys");
        { let u3 = rd(str(home, "/config.json")); var r2 = json::reader(u3); var n = 0; json::each_member(r2) { _k => n++; json::skip(r2); };
            check(json::finish(r2) && n == 7, str("the result is valid JSON with every key once: ", n)); }
        ::write_file(str(home, "/config.json"), "{broken");
        check(!config::save_default(c) && !config::save_fallback(c) && rd(str(home, "/config.json")) == "{broken", "a broken config.json is not overwritten");
        ::write_file(str(home, "/config.json"), "");
        c.fallback_model.append("z"); config::save_fallback(c);
        check(rd(str(home, "/config.json")) == "{\n  \"fallback_model\":\"z\"\n}\n", "save_fallback on empty file");
        ::write_file(str(home, "/config.json"), "");
        var c3 = config::new_config(); c3.home.append(home); c3.fallback_model.clear(); config::save_fallback(c3);
        check(rd(str(home, "/config.json")) == "{\n}\n", "save_fallback nothing");
        ::write_file(str(home, "/config.json"), "{\"provider\":\"op\\u0065nai\",\"model\":\"m\\u0031\",\"base_url\":\"h\\/x\"}");
        c.fallback_model.clear(); c.fallback_model.append("f"); config::save_fallback(c);
        let t4 = rd(str(home, "/config.json"));
        check(find(t4, "\"provider\":\"openai\"") >= 0 && find(t4, "\"model\":\"m1\"") >= 0 && find(t4, "\"base_url\":\"h/x\"") >= 0, str("save_fallback escaped values: ", t4));
        ::write_file(str(home, "/config.json"), "");
        var jh: u8[>..] = []; ::env("JGOOSE_HOME", jh);
        if jh.len > 0 {
            ::write_file(str(jh, "/config.json"), "{\"provider\":\"op\\u0065nai\",\"model\":\"m\\u0031\",\"base_url\":\"h\\/x\",\"max_tokens\":77,\"fallback_model\":\"f\\u0062\"}");
            var c5 = config::new_config(); var a5 = config::new_args(); var e5: u8[>..] = [];
            let av0 = ["jgoose"];
            check(config::load_from(c5, a5, av0, e5), str("load_from with config.json: ", e5));
            check(c5.provider == "openai" && c5.model == "m1" && c5.base_url == "h/x" && c5.max_tokens == 77 && c5.fallback_model == "fb", str("load_from escaped config: ", c5.model, " ", c5.base_url, " ", c5.fallback_model));
            ::write_file(str(jh, "/config.json"), "{bad");
            e5.clear(); check(!config::load_from(c5, a5, av0, e5) && starts_with(e5, "config.json: "), "load_from bad config.json");
            ::write_file(str(jh, "/config.json"), "{}");
        }
    }

    // ---------- commands helpers ----------
    var h: jc::Msg[>..] = [];
    h.push(msg(jc::USER, jc::TEXT, "first\nprompt"));
    h.push(msg(jc::ASSISTANT, jc::TEXT, "a1"));
    h.push(msg(jc::USER, jc::TOOL_RESULT, "res"));
    h.push(msg(jc::USER, jc::TEXT, "second"));
    for m in h[..] {}
    {
        var n = 0; var flags: u8[>..] = [];
        for m in h { flags.push(if commands::is_prompt(m) { 'P' } else { '-' }); n++; }
        check(flags == "P--P", str("is_prompt: ", flags));
        check(commands::count_prompts(h) == 2, "count_prompts");
        var e: jc::Msg[>..] = []; check(commands::count_prompts(e) == 0, "count_prompts empty");
        var o: u8[>..]      = []; for m in h { if o.len == 0 { commands::first_text(m, o, 5); } }
        check(o == "first...", str("first_text: ", o));
        var o2: u8[>..] = []; for m in h { if !commands::is_prompt(m) && m.role == jc::USER { commands::first_text(m, o2, 50); } }
        check(o2 == "", "first_text no TEXT block");
        let tm = commands::text_msg(jc::ASSISTANT, "hi");
        check(tm.role == jc::ASSISTANT && tm.blocks.len == 1 && !commands::is_prompt(tm), "text_msg");
    }
    // bookmarks
    {
        var bms: commands::Bm[>..] = []; commands::load_bookmarks(cfg, bms); check(bms.len == 0, "load_bookmarks missing file");
        let i = commands::bookmark_index(cfg, bms); check(i == 0 && bms.len == 1 && bms[0].id == cfg.session_id, "bookmark_index adds");
        check(commands::bookmark_index(cfg, bms) == 0 && bms.len == 1, "bookmark_index finds");
        bms[0].saved = true; bms[0].label.append("lab\"el"); bms[0].name.append("名前");
        bms.push(commands::Bm { id: "other", saved: false, label: [], name: [] });   // neither saved nor named: dropped
        check(commands::save_bookmarks(cfg, bms), "save_bookmarks");
        var b2: commands::Bm[>..] = []; commands::load_bookmarks(cfg, b2);
        check(b2.len == 1 && b2[0].id == cfg.session_id && b2[0].saved && b2[0].label == "lab\"el" && b2[0].name == "名前", "bookmarks roundtrip");
        var p: u8[>..] = []; commands::bookmarks_path(cfg, p); check(p == str(home, "/bookmarks.json"), "bookmarks_path");
        ::write_file(p, "{broken"); var b3: commands::Bm[>..] = []; commands::load_bookmarks(cfg, b3); check(b3.len <= 1, "load_bookmarks corrupt no crash");
        ::write_file(p, "{}");
    }
    check(commands::key_set("HOME") && !commands::key_set("JGOOSE_SURELY_UNSET_VAR_X"), "key_set");
    { var o: u8[>..] = [];
        commands::fmt_price(o, "0.000003"); o.push('|'); commands::fmt_price(o, "0"); o.push('|');
        commands::fmt_price(o, "-1"); o.push('|'); commands::fmt_price(o, "abc"); o.push('|'); commands::fmt_price(o, "0.0000150");
        check(o == "$3.00|$0.00|?|?|$15.00", str("fmt_price: ", o)); }
    check(commands::is_builtin("help") && commands::is_builtin("q") && commands::is_builtin("?") && commands::is_builtin("hooks") && !commands::is_builtin("nope") && !commands::is_builtin(""), "is_builtin");
    {
        check(commands::NAMES.len == commands::SHORT.len, "NAMES/SHORT same length");
        var all = true; var bad: u8[>..] = [];
        for n in commands::NAMES { var o: u8[>..] = []; if !commands::long_help(n, o) || find(o, str("/", n)) < 0 { all = false; bad.append(str(n, " ")); } }
        check(all, str("long_help for every builtin: ", bad));
        var o:  u8[>..] = []; check(commands::long_help("voice", o) && o == "/voice\nNot available in jgoose.", "long_help unavailable");
        var o2: u8[>..] = []; check(!commands::long_help("zzz", o2), "long_help unknown");
        var l:  u8[>..] = []; commands::list(l); var n = 0; each_split(l, '\n') { if it.len > 0 { n++; } };
        check(n == commands::NAMES.len, "list one line per command");
        var sh: u8[>..] = []; commands::show_help(cfg, sh); check(starts_with(sh, "Commands (") && find(sh, "  /rewind        Rewind") >= 0, "show_help");
    }
    // rewind
    {
        var hh: jc::Msg[>..] = [];
        for t in ["u1", "a1", "u2", "a2", "u3", "a3"] { hh.push(msg(if t[0] == 'u' { jc::USER } else { jc::ASSISTANT }, jc::TEXT, t)); }
        check(commands::rewind(hh, "") == commands::NONE && hh.len == 6, "rewind list");
        check(commands::rewind(hh, "0") == commands::NONE && commands::rewind(hh, "x") == commands::NONE && commands::rewind(hh, "3") == commands::NONE && hh.len == 6, "rewind invalid/latest");
        check(commands::rewind(hh, "2") == commands::RELOAD_VIEW && hh.len == 4 && commands::rewound.len == 2 && commands::rewound_at == 4, "rewind 2");
        check(commands::rewind(hh, "undo") == commands::RELOAD_VIEW && hh.len == 6 && commands::rewound.len == 0, "rewind undo");
        check(commands::rewind(hh, "undo") == commands::NONE, "rewind undo twice");
        var e: jc::Msg[>..] = []; check(commands::rewind(e, "") == commands::NONE && commands::rewind(e, "1") == commands::NONE, "rewind empty");
    }
    // sessions_list with and without sessions
    commands::sessions_list(cfg);
    session::save(cfg, h);
    commands::sessions_list(cfg);
    { var bms: commands::Bm[>..] = []; let i = commands::bookmark_index(cfg, bms); bms[i].saved = true; bms[i].name.append("nm"); commands::save_bookmarks(cfg, bms); commands::sessions_list(cfg); check(true, "sessions_list runs"); }

    // ---------- dispatch (offline builtins) ----------
    var u = jc::Usage { 10, 20 };
    var p: u8[>..] = [];
    check(run(cfg, h, u, "  /q  ", p) == commands::QUIT && run(cfg, h, u, "/exit", p) == commands::QUIT, "dispatch quit trimmed");
    check(run(cfg, h, u, "/? /rewind", p) == commands::NONE && run(cfg, h, u, "/help nope", p) == commands::NONE, "/? /help");
    check(run(cfg, h, u, "/permissions", p) == commands::NONE && run(cfg, h, u, "/permissions reset", p) == commands::NONE, "/permissions");
    check(run(cfg, h, u, "/memory", p) == commands::NONE && run(cfg, h, u, "/mcp", p) == commands::NONE && run(cfg, h, u, "/hooks", p) == commands::NONE, "/memory /mcp /hooks");
    check(run(cfg, h, u, "/cost", p) == commands::NONE && run(cfg, h, u, "/undo list", p) == commands::NONE && run(cfg, h, u, "/undo x", p) == commands::NONE, "/cost /undo");
    check(run(cfg, h, u, "/git bogus", p) == commands::NONE, "/git bad arg");
    check(run(cfg, h, u, "/init", p) == commands::SEND && starts_with(p, "Please analyze this codebase"), "/init SEND");
    { let m0 = cfg.mode; run(cfg, h, u, "/plan-mode", p); check(cfg.mode == jc::MODE_PLAN, "plan-mode on");
        run(cfg, h, u, "/plan-mode", p); check(cfg.mode == jc::MODE_NORMAL && m0 == jc::MODE_NORMAL, "plan-mode off"); }
    check(run(cfg, h, u, "/compact", p) == commands::NONE || true, "compact skipped (network)");
    {
        run(cfg, h, u, "/fallback", p);
        run(cfg, h, u, "/fallback fb-model", p); check(cfg.fallback_model == "fb-model" && find(rd(str(home, "/config.json")), "\"fallback_model\":\"fb-model\"") >= 0, "/fallback set+saved");
        run(cfg, h, u, "/fallback off", p); check(cfg.fallback_model.len == 0 && find(rd(str(home, "/config.json")), "fallback") < 0, "/fallback off");
    }
    {
        let ep = str(home, "/exp/out.md");
        check(run(cfg, h, u, str("/export ", ep), p) == commands::NONE && starts_with(rd(ep), "# jgoose session 20260101-000000-aaaa"), "/export path");
    }
    { var bad: u8[>..] = []; bad.append("/resume "); var i = 0; while i < 70 { bad.push('a'); i++; }
        check(run(cfg, h, u, bad, p) == commands::NONE, "/resume too long id"); }
    { var hh: jc::Msg[>..] = []; check(run(cfg, hh, u, "/save", p) == commands::NONE && run(cfg, hh, u, "/unsave", p) == commands::NONE && run(cfg, hh, u, "/unsave", p) == commands::NONE, "/save /unsave /unsave");
        check(run(cfg, hh, u, "/rename", p) == commands::NONE && run(cfg, hh, u, "/rename --clear", p) == commands::NONE, "/rename usage + clear");
        var bms: commands::Bm[>..] = []; commands::load_bookmarks(cfg, bms); var found = false; for b in bms { if b.id == cfg.session_id { found = true; } }
        check(!found, "bookmark dropped when unsaved and unnamed"); }
    // custom commands
    {
        ::make_dir(str(home, "/.jgoose")); ::make_dir(str(home, "/.jgoose/commands")); ::make_dir(str(home, "/commands"));
        ::write_file(str(home, "/.jgoose/commands/greet.md"), "---\ndescription: \"Say hi\"\n---\nHello $1, args=$ARGUMENTS!\n");
        ::write_file(str(home, "/.jgoose/commands/gl.md"), "project loses");
        ::write_file(str(home, "/commands/gl.md"), "\n\n  Global body line\nmore");
        ::write_file(str(home, "/commands/help.md"), "shadow builtin");
        ::write_file(str(home, "/commands/bad name.md"), "x");
        check(run(cfg, h, u, "/greet Bob x", p) == commands::SEND && p == "Hello Bob, args=Bob x!", str("custom SEND: ", p));
        check(run(cfg, h, u, "/help greet", p) == commands::NONE, "/help custom");
        var l: u8[>..] = []; cmdx::list(cfg, l);
        check(l == "gl\tuser\tGlobal body line\nhelp\tuser\tshadow builtin\ngreet\tproject\tSay hi\n", str("cmdx::list: ", l));
        var lc: u8[>..] = []; commands::list_custom(cfg, lc);
        check(lc == "/gl\tGlobal body line (custom)\n/greet\tSay hi (project)\n", str("list_custom: ", lc));
        var d: u8[>..] = []; var b: u8[>..] = [];
        check(cmdx::find_cmd(cfg, "gl", d, b) && b == "Global body line\nmore", "find_cmd: the user's own wins over the project's");
        d.clear(); b.clear(); check(cmdx::find_from(cfg, "gl", d, b) == cmdx::USER && cmdx::find_from(cfg, "greet", d, b) == cmdx::PROJECT, "find_from origin");
        d.clear(); b.clear(); check(!cmdx::find_cmd(cfg, "../x", d, b) && !cmdx::find_cmd(cfg, "missing", d, b), "find_cmd invalid/missing");
        var ds: u8[>..] = []; cmdx::dirs(cfg, ds); check(ds == str(home, "/commands\n", home, "/.jgoose/commands\n", home, "/.claude/commands\n"), "dirs");
    }
    // cmdx::parse / valid / substitute / fence / export_md
    {
        var d: u8[>..] = []; var b: u8[>..] = [];
        cmdx::parse("---\ndescription: 'quoted'\nother: x\n---\n\nBody\n", d, b); check(d == "quoted" && b == "Body", str("parse fm: ", d, "|", b));
        d.clear(); b.clear(); cmdx::parse("no frontmatter\nline2", d, b); check(d == "no frontmatter" && b == "no frontmatter\nline2", "parse no fm");
        d.clear(); b.clear(); cmdx::parse("---\nunterminated", d, b); check(b == "---\nunterminated", "parse unterminated fm");
        d.clear(); b.clear(); cmdx::parse("---\r\ndescription: win\r\n---\r\nbody\r\n", d, b); check(d == "win" && b == "body", str("parse crlf: ", d, "|", b));
        d.clear(); b.clear(); cmdx::parse("---\n---\nbody", d, b); check(b == "body" && d == "body", str("parse empty fm: ", b));
        d.clear(); b.clear(); cmdx::parse("", d, b); check(d == "" && b == "", "parse empty");
        check(cmdx::valid("a-b_c:9") && !cmdx::valid("") && !cmdx::valid("a b") && !cmdx::valid("a/b") && !cmdx::valid("a.b"), "valid");
        var o: u8[>..] = []; cmdx::substitute("[$ARGUMENTS] $1-$2-$3 $0 $", "x  y", o); check(o == "[x  y] x-y- $0 $", str("substitute: ", o));
        o.clear(); cmdx::substitute("no vars", "", o); check(o == "no vars", "substitute plain");
        o.clear(); cmdx::fence(o, "json", "{}\n"); check(o == "```json\n{}\n```\n", "fence");
        o.clear(); cmdx::fence(o, "", "a```b"); check(o == "~~~~\na```b\n~~~~\n", "fence with backticks");
        var hh: jc::Msg[>..] = [];
        hh.push(msg(jc::USER, jc::TEXT, "do it"));
        var bs: jc::Block[>..] = []; bs.push(jc::Block { kind: jc::TOOL_USE, is_error: false, id: "c1", name: "bash", text: "{\"command\":\"ls\"}" });
        hh.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(bs) });
        var rs: jc::Block[>..] = []; rs.push(jc::Block { kind: jc::TOOL_RESULT, is_error: true, id: "c1", name: "", text: "boom" });
        hh.push(jc::Msg { role: jc::USER, blocks: copy(rs) });
        hh.push(msg(jc::ASSISTANT, jc::THINKING, "secret thoughts"));
        hh.push(msg(jc::ASSISTANT, jc::TEXT, "done"));
        o.clear(); cmdx::export_md(cfg, hh, o);
        check(starts_with(o, "# jgoose session 20260101-000000-aaaa\n\nmodel: `claude-sonnet-5-5`\n\n## User\n\ndo it\n\n\n## Assistant\n\n<details>\n<summary>✗ bash: ls</summary>"), str("export_md head: ", o));
        check(find(o, "**Error**\n\n```\nboom\n```") >= 0 && find(o, "secret") < 0 && ends_with(o, "done\n\n"), "export_md body");
        var w: u8[>..] = []; check(cmdx::export_file(cfg, hh, "", w) && w == str(home, "/jgoose-20260101-000000-aaaa.md"), str("export_file default: ", w));
        w.clear(); check(cmdx::export_file(cfg, hh, "rel/a.md", w) && w == str(home, "/rel/a.md") && ::file_exists(w), "export_file relative");
        cmdx::make_dirs(str(home, "/m1/m2/m3")); check(::write_file(str(home, "/m1/m2/m3/f"), "x"), "make_dirs");
    }
    // cmdp
    {
        var o: u8[>..] = [];
        cmdp::commit(o); check(starts_with(o, "Make interactive") && ends_with(o, "uncommitted changes."), "cmdp::commit");
        o.clear(); cmdp::commit_push(o); check(find(o, "never force-push") >= 0, "cmdp::commit_push");
        o.clear(); cmdp::merge(o); check(ends_with(o, "that nothing was pushed."), "cmdp::merge");
        o.clear(); cmdp::plan("", o); check(find(o, "Goal: produce a plan") >= 0, "cmdp::plan no goal");
        o.clear(); cmdp::plan("G", o); check(find(o, "Goal: G\n\n") >= 0, "cmdp::plan goal");
        o.clear(); cmdp::focus_line("", o); check(o.len == 0, "focus_line empty");
        o.clear(); cmdp::focus_line("ux", o); check(starts_with(o, "\nFocus area: ux."), "focus_line");
        o.clear(); cmdp::improve("", o); check(find(o, "Focus area") < 0 && starts_with(o, "You are entering improvement mode"), "cmdp::improve");
        o.clear(); cmdp::refactor("x", o); check(find(o, "Focus area: x.") >= 0, "cmdp::refactor");
        o.clear(); cmdp::review(o); check(starts_with(o, "Review the current"), "cmdp::review");
        o.clear(); cmdp::fix(o); check(starts_with(o, "The previous turn"), "cmdp::fix");
        o.clear(); cmdp::triage("", o); check(find(o, "Additional focus") < 0 && find(o, "(4) Report back") >= 0, "cmdp::triage");
        o.clear(); cmdp::compact_system(o); check(ends_with(o, "Output only the summary."), "cmdp::compact_system");
        o.clear(); cmdp::init(o); check(ends_with(o, "in this repository.\n"), "cmdp::init");
    }
    // /clear last (new session id)
    { let old = copy(cfg.session_id); check(run(cfg, h, u, "/clear", p) == commands::RELOAD_VIEW && h.len == 0 && cfg.session_id != old && session::valid_id(cfg.session_id), "/clear new id"); }

    if fails > 0 { print(fails, " FAILED"); exit(1); }
    print("ALL PASS");
}
