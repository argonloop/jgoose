// One plain model call without tools, for the subcommands that need a text back (tune, compile, run).
// Without tools nothing the text says can act.
namespace oneshot;
import std;
import os;
import src.types;
import src.sys;
import src.ui;
import src.config;
import src.provider;
import src.sandbox;
import src.session;

// The full configuration (provider, model, key) for a subcommand. Loading it also picks a sandbox mode for a chat and
// exports it; that is put back, so that runs started from here choose their own.
fn configure(cfg: jc::Config&, model: const u8[:], err: u8[>..]&) -> bool {
    var old:  u8[>..]          = []; ::env("JGOOSE_SANDBOX", old);
    var argv: const u8[:][>..] = [];
    argv.push("jgoose");
    if model.len > 0 { argv.push("--model"); argv.push(model); }
    var args = config::new_args();
    guard config::load_from(cfg, args, argv, err) else { return false; }
    var w: u8[>..] = [];
    sandbox::apply(cfg, sandbox::OFF, w);
    sandbox::chosen = false;
    sys::setenv("JGOOSE_SANDBOX", old);
    var id: u8[>..] = []; session::new_id(id);
    cfg.session_id.clear(); cfg.session_id.append(id);
    cfg.headless = true; ui::headless = true;
    return true;
}

fn ask(cfg: const jc::Config&, system: const u8[:], prompt: const u8[:], out: u8[>..]&, usage: jc::Usage&, err: u8[>..]&) -> bool {
    var h:  jc::Msg[>..]   = [];
    var bs: jc::Block[>..] = [];
    bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: prompt });
    h.push(jc::Msg { role: jc::USER, blocks: copy(bs) });
    guard provider::complete(cfg, system, "", h, usage, err) else { return false; }
    var i = 0;
    for m in h { i++; guard i == h.len && m.role == jc::ASSISTANT; for b in m.blocks { if b.kind == jc::TEXT { out.append(b.text); } } }
    guard trim(out).len > 0 else { err.append("the model sent an empty reply"); return false; }
    return true;
}

// The JSON object of a reply: the last ```json block, else everything from the first { to the last }.
fn json_of(reply: const u8[:], out: u8[>..]&) {
    var at: i64 = -1; var i: i64 = 0;
    loop {
        let f = find(reply[i..], "```json");
        guard f >= 0 else { break; }
        at = i + f + 7; i = at;
    }
    if at >= 0 {
        let e = find(reply[at..], "\n```");
        out.append(trim(if e >= 0 { reply[at..at + e] } else { reply[at..] }));
        return;
    }
    let a = find(reply, "{"); var b: i64 = reply.len - 1;
    while b >= 0 && reply[b] != '}' { b--; }
    if a >= 0 && b > a { out.append(reply[a..b + 1]); }
}
