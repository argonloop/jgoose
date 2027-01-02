// jgoose: a coding agent in Goose. Entry point. OWNER: coordinator.
import std;
import os;
import src.types;
import src.sys;
import src.ui;
import src.config;
import src.session;
import src.agent;
import src.commands;
import src.tui;
import src.tui_attach;
import src.mcp;
import src.hooks;
import json;
import src.cli_pipe;
import src.cli_cmds;
import src.cmd_audit;
import src.cmd_trust;
import src.inj;
import src.proof;
import src.meta;
import src.jobs;
import src.doctor;

fn main() {
    // The provider API keys are hidden from other programs by now: native/shim.h does that before main() (jc_keys_start).
    let dc = doctor::cli();   // reports a refused data directory as a failed check
    if dc >= 0 { exit(dc); }
    // A data directory inside the project: nothing reads it, no subcommand either. --version and --help need none.
    var why: u8[>..] = [];
    if config::home_in_project(why) {
        let a = ::args();
        let one = if a.len == 2 { a[1] } else { "" };
        if one == "--version" || one == "-V" { print("jgoose ", jc::VERSION); return; }
        if one == "--help" || one == "-h" { config::usage(); return; }
        ui::error(why); exit(2);
    }
    config::export_home();
    let rc = clicmd::maybe_run();
    if rc >= 0 { exit(rc); }
    let kc = cmdau::cli();
    if kc >= 0 { exit(kc); }
    let tc = cmdtr::cli();
    if tc >= 0 { exit(tc); }
    var cfg = config::new_config();
    var args = config::new_args();
    var err: u8[>..] = [];
    if !config::load(cfg, args, err) { ui::error(err); exit(2); }
    if args.version { print("jgoose ", jc::VERSION); return; }
    if args.tls_info { var t: u8[>..] = []; sys::tls_info(t); ::write_stdout(t); return; }
    if args.help { config::usage(); return; }
    if args.list_sessions { var l: u8[>..] = []; session::list(cfg, l); ::write_stdout(l); return; }

    var history: jc::Msg[>..] = [];
    each_split(args.allow, ',') { let t = trim(it); if t.len > 0 { agent::allow(t); } };
    if args.resume.len > 0 {
        if !session::resume(cfg, args.resume, history, err) { ui::error(err); exit(1); }
        cfg.session_id.clear(); cfg.session_id.append(args.resume);
    } else {
        var id: u8[>..] = [];
        if args.session.len > 0 {
            if !session::valid_id(args.session) || session::exists(cfg, args.session) { ui::error(str("session id is invalid or already used: ", args.session)); exit(2); }
            id.append(args.session);
        } else { session::new_id(id); }
        cfg.session_id.clear(); cfg.session_id.append(id);
    }
    var usage = jc::Usage { 0, 0 };
    ui::headless = cfg.headless;
    if args.stream { ui::live = ui::LIVE_JSON; }
    else if cfg.headless && !args.json && sys::isatty(1) != 0 { ui::live = ui::LIVE_TEXT; }
    guard !args.go_on || (args.resume.len > 0 && cfg.headless) else { ui::error("--continue needs --resume ID and -p or --json"); exit(2); }
    mcp::start(cfg);
    if args.go_on {   // an interrupted unattended run: the cost so far counts against the budget
        var m = meta::M {}; if meta::load(cfg, cfg.session_id, m) { usage.cost_usd = m.cost; }
        args.prompt.clear();
        args.prompt.append("[jgoose] The run was interrupted and has been restarted. The last step may have been done only partly, so check the current state first. Then finish the task.");
    }
    if cfg.headless || args.prompt.len > 0 {
        var mn: u8[>..] = []; mcp::untrusted_notice(cfg, mn);
        if mn.len > 0 { ui::error(mn); }
        guard args.prompt.len > 0 else { ui::error("no prompt (use -p \"task\" or -p - to read stdin)"); mcp::stop(); exit(2); }
        var ctx: u8[>..] = [];   // text from stdin: kept apart from the typed task, which alone is scanned for @file
        if args.stdin_read {   // -p -: the whole prompt was piped, but for what the jgoose that started this one says its user typed
            let typed = min(args.stdin_typed, args.prompt.len);
            ctx.append(args.prompt[typed..]); args.prompt.resize(typed);
        } else if args.print && !args.go_on {
            var piped: u8[>..] = [];
            let tr = clipipe::read(piped, 1000);
            clipipe::attach(ctx, piped, tr);
            if tr { ui::error("stdin truncated to 200 KB"); }
        }
        var notes: u8[>..] = [];
        history.push(att::build_with(cfg, args.prompt, ctx, notes));
        if notes.len > 0 { ui::error(trim_end(notes)); }
        let n0 = history.len;
        ui::live_event("start", "session", cfg.session_id, "model", cfg.model, -1);
        let ok = agent::run_turn(cfg, history, usage);
        let saved = agent::save_session(cfg, history);
        mcp::stop();
        if !cfg.headless { print(""); exit(if ok { 0 } else { 1 }); }
        // final assistant text: text blocks of the last assistant message
        var result: u8[>..] = [];
        var idx = 0;
        let from = if agent::compact_len > 0 { agent::compact_len } else { n0 };   // a summary replaced the older messages
        for m in history { idx++; guard idx > from && m.role == jc::ASSISTANT;
            var t: u8[>..] = [];
            for b in m.blocks { if b.kind == jc::TEXT { t.append(b.text); } }
            if t.len > 0 { result.clear(); result.append(t); } }
        if args.json {
            var o: u8[>..] = [];
            o.push('{');
            if args.stream { json::format_key(o, "type"); json::format_string(o, "result"); o.push(','); }
            json::format_key(o, "result"); json::format_string(o, result);
            o.push(','); json::format_key(o, "session"); json::format_string(o, cfg.session_id);
            o.push(','); json::format_key(o, "model"); json::format_string(o, cfg.model);
            o.push(','); json::format_key(o, "usage"); o.push('{');
            json::format_key(o, "input_tokens"); json::format_int(o, usage.input_tokens); o.push(',');
            json::format_key(o, "output_tokens"); json::format_int(o, usage.output_tokens); o.push('}');
            o.push(','); json::format_key(o, "cost_usd"); format_flt(o, usage.cost_usd, 6);
            o.push(','); json::format_key(o, "is_error"); json::format_bool(o, !ok);
            o.push(','); json::format_key(o, "session_saved"); json::format_bool(o, saved);
            o.push(','); json::format_key(o, "untrusted"); json::format_bool(o, inj::source.len > 0);
            if proof::check.len > 0 {
                o.push(','); json::format_key(o, "check_passed"); json::format_bool(o, proof::passed);
                o.push(','); json::format_key(o, "attempts"); json::format_int(o, proof::tries);
                o.push(','); json::format_key(o, "receipt"); json::format_string(o, proof::receipt);
            }
            o.append("}\n");
            ::write_stdout(o);
        } else if ui::live == ui::LIVE_TEXT { ui::end_line();   // already shown as it arrived
        } else if result.len > 0 { ::write_stdout(trim_end(result)); ::write_stdout("\n"); }
        ::flush_stdout();
        exit(if ok { 0 } else { 1 });
    }
    if sys::isatty(0) != 0 && sys::isatty(1) != 0 && !args.plain {
        tui::run(cfg, history, usage);
        agent::save_session(cfg, history);
        mcp::stop();
        return;
    }
    ui::info(str("jgoose ", jc::VERSION, " | ", config::provider_label(cfg), " · ", cfg.model, " | session ", cfg.session_id, " | /help, /quit"));
    var hn: u8[>..] = []; hooks::untrusted_notice(cfg, hn);
    if hn.len > 0 { ui::info(hn); }
    var mn: u8[>..] = []; mcp::untrusted_notice(cfg, mn);
    if mn.len > 0 { ui::info(mn); }
    var jn: u8[>..] = []; jobs::notice(cfg, jn);
    if jn.len > 0 { ui::info(jn); }
    // A pipe into this loop is a script, not data: a line can be a slash command (/hooks trust too), a ! shell command
    // or name an @file. That is wanted, scripts and the tests drive jgoose this way, so it is said once and not refused.
    if sys::isatty(0) == 0 { ui::error(ui::PIPED_LINES); }
    loop {
        var line: u8[>..] = [];
        guard ui::prompt(line) else { break; }
        guard line.len > 0 else { continue; }
        var p: u8[>..] = [];
        if line[0] == '/' {
            let act = commands::dispatch(cfg, history, usage, line, p);
            if act == commands::QUIT { break; }
            guard act == commands::SEND || act == commands::SIDE else { continue; }
            history.push(agent::ctext_msg(jc::USER, p));
        } else {
            if agent::preprocess(cfg, line, p) == 1 { continue; }
            var notes: u8[>..] = [];
            history.push(att::build(cfg, p, notes));
            if notes.len > 0 { ui::error(trim_end(notes)); }
        }
        agent::run_turn(cfg, history, usage);
        agent::save_session(cfg, history);
    }
    mcp::stop();
}
