// Slash commands of the sessions lane (O7): /branch, /try, /compare. OWNER: that lane only.
// run() returns a commands action code: 0 NONE (handled, output shown via ui::), 2 SEND (send `prompt`
// as a user message), 4 RELOAD_VIEW (history replaced). help() appends "/help <name>" text, false if unknown.
namespace cmdbr;
import std;
import src.types;
import src.ui;
import src.session;
import src.meta;
import src.branch_tree;
import src.branch_try;

fn branch(cfg: jc::Config&, history: jc::Msg[>..]&, arg: const u8[:]) -> i32 {
    if arg == "list" || arg == "tree" {
        var out: u8[>..] = []; brtree::tree(cfg, cfg.session_id, out);
        out.append("/resume <id> switches to a branch");
        ui::info(out); return 0;
    }
    let total = brtree::count_prompts(history);
    guard total > 0 else { ui::error("nothing to branch: no messages yet"); return 0; }
    var n = total;
    if arg.len > 0 {
        let v, ok = parse_int(arg);
        guard ok && v >= 1 && v <= total else { ui::error(str("usage: /branch [N] with N in 1..", total, ", or /branch list")); return 0; }
        n = v;
    }
    guard session::save(cfg, history) else { ui::error("cannot save the current session"); return 0; }
    var old:  u8[>..]      = []; old.append(cfg.session_id);
    var kept: jc::Msg[>..] = []; brtree::cut(history, n, kept);
    var id:   u8[>..]      = []; session::new_id(id);
    // the parent's lock is kept until the branch is saved: a failed branch leaves the parent as it was, still locked
    guard session::claim_aside(cfg, id) else { var w: u8[>..] = []; session::why(id, w); ui::error(w); return 0; }
    cfg.session_id.clear(); cfg.session_id.append(id);
    if !session::save(cfg, kept) || !meta::inherit(cfg, old, id) || !brtree::write_link(cfg, id, old, n) {
        session::settle(false);
        cfg.session_id.clear(); cfg.session_id.append(old);
        ui::error("cannot save the branch"); return 0;
    }
    session::settle(true);
    history.clear(); for m in kept { history.push(copy(m)); }
    ui::info(str("branched at message ", n, " into ", id, " (", history.len, " messages)\nreturn with: /resume ", old));
    return 4;
}

fn run(cfg: jc::Config&, history: jc::Msg[>..]&, usage: jc::Usage&, cmd: const u8[:], arg: const u8[:], prompt: u8[>..]&) -> i32 {
    if cmd == "branch" { return branch(cfg, history, trim(arg)); }
    if cmd == "try" { brtry::run_try(cfg, history, arg); return 0; }
    if cmd == "compare" { brtry::run_compare(cfg, arg); return 0; }
    return 0;
}

fn help(name: const u8[:], out: u8[>..]&) -> bool {
    if name == "branch" {
        out.append("/branch [N]   fork this session at user message N (default: latest) into a new session and switch to it\n/branch list  show the branch tree of this session");
        return true;
    }
    if name == "try" {
        out.append("/try [--check \"command\"] <approach A> | <approach B> [| C | D]\nWith --check (or /until) the command runs on every result and the cheapest that passes is suggested.\nIn a clean git repo, runs each approach (plus your last prompt as the goal) as a headless child jgoose\nin its own worktree under .jgoose-try/<n> on branch jgoose-try/<n>, in parallel. Then use /compare.");
        return true;
    }
    if name == "compare" {
        out.append("/compare        summary of the pending /try approaches\n/compare <n>    diff of approach n vs the base\n/compare keep <n>  merge approach n into the current branch (never forced; refuses if dirty), remove all try worktrees\n/compare keep best  merge the cheapest that passed the check\n/compare drop   remove all try worktrees and branches");
        return true;
    }
    return false;
}
