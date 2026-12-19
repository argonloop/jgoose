// The agent turn loop. OWNER: coordinator.
namespace agent;
import std;
import src.types;
import src.provider;
import src.tools;
import src.ui;

fn system_prompt(cfg: const jc::Config&, out: u8[>..]&) {
    out.append("You are jcode, a helpful, proactive, persistent coding agent running in a terminal. ");
    out.append("Use the tools to inspect and change files and run commands. Be concise. Working directory: ");
    out.append(cfg.cwd);
}

// Runs model turns until the assistant stops calling tools. Returns false on provider error.
fn run_turn(cfg: const jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&) -> bool {
    var system: u8[>..] = []; system_prompt(cfg, system);
    var schema: u8[>..] = []; tools::schema_json(schema);
    var steps = 0;
    loop {
        steps++;
        guard steps <= 100 else { ui::error("agent: step limit reached"); return false; }
        var err: u8[>..] = [];
        guard provider::complete(cfg, system, schema, history, usage, err) else { ui::error(err); return false; }
        var results: jc::Block[>..] = [];
        var cancelled = false;
        var idx = 0;
        for m in history { idx++; guard idx == history.len; for b in m.blocks {
            guard b.kind == jc::TOOL_USE;
            ui::tool_start(b.name, b.text);
            var out: u8[>..] = [];
            let ok = tools::exec(cfg, b.name, b.text, out);
            ui::tool_end(b.name, out, !ok);
            if find(out, "[cancelled by user]") >= 0 { cancelled = true; }
            results.push(jc::Block { kind: jc::TOOL_RESULT, is_error: !ok, id: copy(b.id), name: copy(b.name), text: copy(out) });
        } }
        guard results.len > 0 else { return true; }
        history.push(jc::Msg { role: jc::USER, blocks: copy(results) });
        if cancelled { ui::error("cancelled"); return false; }   // Esc/Ctrl+C stops the whole turn
    }
}
