// jcode-goose: a coding agent in Goose. Entry point. OWNER: coordinator.
import std;
import os;
import src.types;
import src.sys;
import src.ui;
import src.config;
import src.session;
import src.agent;

let VERSION = "0.1.0";

fn user_msg(text: const u8[:]) -> jc::Msg {
    var bs: jc::Block[>..] = [];
    bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: text });
    return jc::Msg { role: jc::USER, blocks: copy(bs) };
}

fn main() {
    var cfg = config::new_config();
    var args = config::new_args();
    var err: u8[>..] = [];
    if !config::load(cfg, args, err) { ui::error(err); exit(2); }
    if args.version { print("jcode-goose ", VERSION); return; }
    if args.help { config::usage(); return; }
    if args.list_sessions { var l: u8[>..] = []; session::list(cfg, l); ::write_stdout(l); return; }

    var history: jc::Msg[>..] = [];
    if args.resume.len > 0 {
        if !session::load(cfg, args.resume, history, err) { ui::error(err); exit(1); }
        cfg.session_id.clear(); cfg.session_id.append(args.resume);
    } else {
        var id: u8[>..] = []; session::new_id(id); cfg.session_id.clear(); cfg.session_id.append(id);
    }
    var usage = jc::Usage { 0, 0 };
    if args.prompt.len > 0 {
        history.push(user_msg(args.prompt));
        let ok = agent::run_turn(cfg, history, usage);
        session::save(cfg, history);
        print("");
        exit(if ok { 0 } else { 1 });
    }
    ui::info(str("jcode-goose ", VERSION, " | ", cfg.provider, "/", cfg.model, " | session ", cfg.session_id, " | /exit to quit"));
    loop {
        var line: u8[>..] = [];
        guard ui::prompt(line) else { break; }
        guard line.len > 0 else { continue; }
        if line == "/exit" || line == "/quit" { break; }
        history.push(user_msg(line));
        agent::run_turn(cfg, history, usage);
        session::save(cfg, history);
    }
}
