// Run: JGOOSE_HOME=$(mktemp -d) ./ui_commands_test
import std;
import os;
import src.types;
import src.config;
import src.commands;
import src.commands_custom;
import src.tui_attach;

fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); exit(1); } print("ok   ", what); }

fn blk(kind: u8, id: const u8[:], name: const u8[:], text: const u8[:], err: bool) -> jc::Block {
    return jc::Block { kind: kind, is_error: err, id: id, name: name, text: text };
}

fn main() {
    var home: u8[>..] = [];
    guard ::env("JGOOSE_HOME", home) && home.len > 0 else { print("set JGOOSE_HOME to a temp dir"); exit(2); }
    let cwd = str(home, "/proj");
    ::make_dir(home); ::make_dir(str(home, "/sessions")); ::make_dir(cwd);

    // ---- config: -p / --json / model@provider / fallback ----
    var cfg = config::new_config(); var args = config::new_args(); var err: u8[>..] = [];
    var argv: (const u8[:])[>..] = [];
    argv.push("jgoose"); argv.push("-p"); argv.push("say ok"); argv.push("--json"); argv.push("--model"); argv.push("m/x@openrouter");
    check(config::load_from(cfg, args, argv, err), "load_from -p --json");
    check(cfg.headless && args.json && args.print, "headless flags");
    check(args.prompt == "say ok", "-p prompt");
    check(cfg.model == "m/x" && config::provider_label(cfg) == "openrouter", "--model id@provider");

    cfg.home.clear(); cfg.home.append(home); cfg.cwd.clear(); cfg.cwd.append(cwd);
    cfg.session_id.clear(); cfg.session_id.append("20260101-000000-beef");
    var h: jc::Msg[>..] = [];
    var u = jc::Usage { 10, 20 };
    var p: u8[>..] = [];
    check(commands::dispatch(cfg, h, u, "/fallback openai/gpt-5.4-mini", p) == commands::NONE, "/fallback set");
    check(cfg.fallback_model == "openai/gpt-5.4-mini", "fallback in cfg");
    var c2 = config::new_config(); var a2 = config::new_args(); var e2: u8[>..] = [];
    var argv2: (const u8[:])[>..] = []; argv2.push("jgoose");
    check(config::load_from(c2, a2, argv2, e2), "reload config");
    check(c2.fallback_model == "openai/gpt-5.4-mini", "fallback persisted in config.json");
    check(!c2.headless, "not headless without -p");
    commands::dispatch(cfg, h, u, "/fallback off", p);
    var c3 = config::new_config(); var a3 = config::new_args(); var e3: u8[>..] = [];
    config::load_from(c3, a3, argv2, e3);
    check(c3.fallback_model.len == 0, "/fallback off persisted");

    // ---- custom commands ----
    var body: u8[>..] = []; var desc: u8[>..] = [];
    cmdx::parse("---\ndescription: \"Say hi\"\nmodel: x\n---\nHello $1 and $2: $ARGUMENTS\n", desc, body);
    check(desc == "Say hi", "frontmatter description");
    check(body == "Hello $1 and $2: $ARGUMENTS", "frontmatter stripped");
    var out: u8[>..] = []; cmdx::substitute(body, "a b c", out);
    check(out == "Hello a and b: a b c", "$ARGUMENTS and $N substitution");
    out.clear(); cmdx::substitute("[$3]", "a", out);
    check(out == "[]", "missing $N empty");

    ::make_dir(str(cwd, "/.jgoose")); ::make_dir(str(cwd, "/.jgoose/commands"));
    ::make_dir(str(home, "/commands"));
    ::write_file(str(cwd, "/.jgoose/commands/greet.md"), "---\ndescription: project greet\n---\nProject greet $ARGUMENTS");
    ::write_file(str(home, "/commands/greet.md"), "---\ndescription: global greet\n---\nGlobal greet $ARGUMENTS");
    ::write_file(str(cwd, "/.jgoose/commands/ponly.md"), "---\ndescription: project only\n---\nProject only $ARGUMENTS");
    ::write_file(str(home, "/commands/gonly.md"), "Global only $1");
    ::write_file(str(home, "/commands/help.md"), "should never win");
    check(commands::dispatch(cfg, h, u, "/greet Bob", p) == commands::SEND && p == "Global greet Bob", "the user's command wins over a project command of the same name");
    p.clear();
    check(commands::dispatch(cfg, h, u, "/ponly Bob", p) == commands::SEND && p == "Project only Bob", "project command");
    p.clear();
    check(commands::dispatch(cfg, h, u, "/gonly x y", p) == commands::SEND && p == "Global only x", "global command");
    p.clear();
    check(commands::dispatch(cfg, h, u, "/help", p) == commands::NONE && p.len == 0, "built-in wins over custom");
    var cl: u8[>..] = []; commands::list_custom(cfg, cl);
    check(find(cl, "/greet\tglobal greet (custom)") >= 0 && find(cl, "/gonly\tGlobal only $1 (custom)") >= 0 && find(cl, "/ponly\tproject only (project)") >= 0, str("autocomplete list: ", cl));
    check(find(cl, "/help\t") < 0, "built-in not listed as custom");

    // ---- /export ----
    var b1: jc::Block[>..] = []; b1.push(blk(jc::TEXT, "", "", "list files", false));
    h.push(jc::Msg { role: jc::USER, blocks: copy(b1) });
    var b2: jc::Block[>..] = [];
    b2.push(blk(jc::THINKING, "", "", "SECRET THOUGHT", false));
    b2.push(blk(jc::TEXT, "", "", "Let me look.", false));
    b2.push(blk(jc::TOOL_USE, "t1", "bash", "{\"command\":\"ls\"}", false));
    h.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(b2) });
    var b3: jc::Block[>..] = []; b3.push(blk(jc::TOOL_RESULT, "t1", "bash", "a.txt\nb.txt", false));
    h.push(jc::Msg { role: jc::USER, blocks: copy(b3) });
    var b4: jc::Block[>..] = []; b4.push(blk(jc::TEXT, "", "", "Two files.", false));
    h.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(b4) });
    check(commands::dispatch(cfg, h, u, "/export", p) == commands::NONE, "/export");
    var md: u8[>..] = [];
    check(::read_file(str(cwd, "/jgoose-20260101-000000-beef.md"), md), "default export path");
    print(md);
    check(find(md, "## User\n\nlist files") >= 0 && find(md, "## Assistant\n\nLet me look.") >= 0, "user/assistant text");
    check(find(md, "<details>\n<summary>bash: ls</summary>") >= 0, "tool call collapsed");
    check(find(md, "{\"command\":\"ls\"}") >= 0 && find(md, "a.txt\nb.txt") >= 0, "tool input and output");
    check(find(md, "SECRET THOUGHT") < 0, "thinking omitted");
    check(find(md, "Two files.") >= 0, "final answer");
    commands::dispatch(cfg, h, u, "/export x.md", p);
    check(::file_exists(str(cwd, "/x.md")), "/export <path>");

    // ---- @image attach ----
    ::write_file(str(cwd, "/pic.png"), "\x89PNG fake");
    ::write_file(str(cwd, "/n.txt"), "note body");
    var notes: u8[>..] = [];
    let m = att::build(cfg, "what is @pic.png and @n.txt?", notes);
    var kinds: u8[>..] = []; var b64: u8[>..] = []; var txt: u8[>..] = [];
    for b in m.blocks { kinds.push('0' + b.kind); if b.kind == jc::IMAGE { b64.append(b.text); check(b.name == "image/png", "media type"); } else { txt.append(b.text); } }
    check(kinds == "04", "text + image blocks");
    check(b64 == "iVBORyBmYWtl", "base64 image data");
    check(find(txt, "<file path=\"n.txt\">\nnote body") >= 0, "text file still inlined");
    print("all ui_commands tests passed");
}
