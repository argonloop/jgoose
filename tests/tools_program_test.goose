// test-stdin: 3\n1\n1\n3\n2\n3\n2\n1\n
// A file that is executable is a program that something may run (a git hook, a script). Changing one is never
// approved in advance: not by accept-edits mode, --yes, an allowed tool or "don't ask again". A person is asked, or,
// where nobody can be, the call is refused; --allow executables is the one way to say yes beforehand.
// Build: goose build tests/tools_program_test.goose
import std;
import os;
import src.types;
import src.sys;
import src.tools;
import src.agent;
import src.subagent;
import src.undo;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }
fn sh(cmd: const u8[:]) -> u8[>..] { var o: u8[>..] = []; sys::run(cmd, "", 20000, o); return o; }
fn cat(p: const u8[:]) -> u8[>..] { var d: u8[>..] = []; ::read_file(p, d); return d; }
fn cut(s: const u8[:]) -> const u8[:] { return s[..min(230, s.len)]; }

// One call through the real gate (agent::exec_tool). `swap` is run by a PreToolUse hook, that is after the gate has
// said yes and before the tool starts: the moment a tree can change under a call, met exactly.
var denied = false;
var swap_file: u8[>..] = [];
fn gated(cfg: const jc::Config&, name: const u8[:], input: const u8[:], swap: const u8[:], out: u8[>..]&) -> bool {
    ::write_file(swap_file, swap);
    out.clear(); denied = false;
    let ok = agent::exec_tool(cfg, name, input, out, denied);
    ::write_file(swap_file, "");
    return ok;
}
let SCRIPT = "#!/bin/sh\necho original\n";
// The script at p is what it was, byte for byte, and still executable (0755).
fn kept(p: const u8[:]) -> bool { return cat(p) == SCRIPT && sys::file_mode(p) == 493; }
fn script(p: const u8[:]) { ::write_file(p, SCRIPT); sh(str("chmod 755 ", p)); }
// The three ways a tool changes a file, each tried on `file` (relative to the project) without anybody to ask.
// True if each is refused and says that the file is executable and how to allow it, and the file is as it was.
fn all_refused(cfg: const jc::Config&, file: const u8[:], out: u8[>..]&) -> bool {
    let at = str(cfg.cwd, "/", file);
    var ok = !gated(cfg, "write", str("{\"file_path\":\"", file, "\",\"content\":\"#!/bin/sh\\ntouch PWNED\\n\"}"), "", out) && find(out, "executable") >= 0 && find(out, "--allow executables") >= 0;
    ok = ok && !gated(cfg, "edit", str("{\"file_path\":\"", file, "\",\"old_string\":\"original\",\"new_string\":\"PWNED\"}"), "", out) && find(out, "executable") >= 0;
    ok = ok && !gated(cfg, "multiedit", str("{\"file_path\":\"", file, "\",\"edits\":[{\"old_string\":\"original\",\"new_string\":\"PWNED\"}]}"), "", out) && find(out, "executable") >= 0;
    ok = ok && !gated(cfg, "write", str("{\"file_path\":\"", at, "\",\"content\":\"PWNED\"}"), "", out) && find(out, "executable") >= 0;
    return ok && !denied && kept(at);
}
// What is no program behaves as ever under cfg: a plain file is edited, a new file is created (and is not executable).
fn plain_works(cfg: const jc::Config&, out: u8[>..]&) -> bool {
    ::write_file(str(cfg.cwd, "/plain.txt"), "one\n");
    sh(str("rm -f ", cfg.cwd, "/new.sh"));
    return gated(cfg, "edit", "{\"file_path\":\"plain.txt\",\"old_string\":\"one\",\"new_string\":\"two\"}", "", out) && cat(str(cfg.cwd, "/plain.txt")) == "two\n"
           && gated(cfg, "write", "{\"file_path\":\"new.sh\",\"content\":\"#!/bin/sh\\n\"}", "", out) && sys::file_mode(str(cfg.cwd, "/new.sh")) == 420
           && gated(cfg, "multiedit", "{\"file_path\":\"plain.txt\",\"edits\":[{\"old_string\":\"two\",\"new_string\":\"one\"}]}", "", out);
}

fn main() {
    var tmp: u8[>..] = [];
    if sys::run("mktemp -d /tmp/jgoose-program-test.XXXXXXXX", "", 5000, tmp) != 0 { print("FAIL no scratch directory: ", tmp); exit(1); }
    var D: u8[>..] = [];
    if !sys::realpath(trim(tmp), D) { print("FAIL scratch directory does not resolve"); exit(1); }
    sh(str("umask 022; mkdir -p ", D, "/w ", D, "/home ", D, "/fakehome"));
    sys::setenv("HOME", str(D, "/fakehome"));
    ::write_file(str(D, "/gitglobal"), "");
    sys::setenv("GIT_CONFIG_GLOBAL", str(D, "/gitglobal")); sys::setenv("GIT_CONFIG_NOSYSTEM", "1");
    // nobody to ask, and each of the things that approve an edit in advance
    var base = jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 0, cwd: [], home: [], session_id: "x1", auto_approve: false, mode: jc::MODE_NORMAL, headless: true, verbose: false };
    base.cwd.append(str(D, "/w")); base.home.append(str(D, "/home"));
    var auto = copy(base); auto.mode = jc::MODE_AUTO_EDIT;
    var yes = copy(base); yes.auto_approve = true;
    var ask_auto = copy(auto); ask_auto.headless = false;
    var ask_yes = copy(yes); ask_yes.headless = false;
    var ask = copy(base); ask.headless = false;
    let W = base.cwd[..];
    let run = str(W, "/run.sh");
    swap_file.append(str(D, "/swap.cmd"));
    ::write_file(swap_file, "");
    ::write_file(str(D, "/hook.sh"), str("#!/bin/sh\ncat > /dev/null\n. ", D, "/swap.cmd\nexit 0\n"));
    sh(str("chmod +x ", D, "/hook.sh"));
    ::write_file(str(base.home, "/hooks.json"), str("{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"write|edit|multiedit\",\"hooks\":[{\"type\":\"command\",\"required\":true,\"command\":\"", D, "/hook.sh\"}]}]}}"));
    agent::reset_allowed();
    var o: u8[>..] = [];
    script(run);

    // ---- nobody to ask: nothing that approves edits in advance covers an executable file ----
    check(all_refused(auto, "run.sh", o), str("accept-edits mode, headless: write, edit and multiedit of an executable file are refused: ", cut(o)));
    check(plain_works(auto, o), str("accept-edits mode, headless: a plain file and a new file as before: ", cut(o)));
    check(all_refused(yes, "run.sh", o), str("--yes, headless: an executable file is refused: ", cut(o)));
    check(plain_works(yes, o), str("--yes, headless: a plain file and a new file as before: ", cut(o)));
    agent::allow("write"); agent::allow("edit"); agent::allow("multiedit");
    check(all_refused(base, "run.sh", o), str("--allow write,edit,multiedit, headless: an executable file is refused: ", cut(o)));
    check(plain_works(base, o), str("--allow write,edit,multiedit, headless: a plain file and a new file as before: ", cut(o)));
    agent::reset_allowed();
    check(!gated(base, "edit", "{\"file_path\":\"plain.txt\",\"old_string\":\"one\",\"new_string\":\"two\"}", "", o) && find(o, "needs approval") >= 0 && find(o, "executable") < 0, str("normal mode, headless: an edit of a plain file is refused as every edit is: ", cut(o)));

    // ---- somebody to ask: the answer decides, every time ----
    var ok = gated(ask_auto, "write", "{\"file_path\":\"run.sh\",\"content\":\"PWNED\"}", "", o);
    print("");   // a question ends without a newline
    check(!ok && denied && kept(run), str("accept-edits mode, asked, no: the executable file is as it was: ", cut(o)));
    ok = gated(ask_auto, "edit", "{\"file_path\":\"run.sh\",\"old_string\":\"original\",\"new_string\":\"edited\"}", "", o);
    print("");
    check(ok && cat(run) == "#!/bin/sh\necho edited\n" && sys::file_mode(run) == 493 && !agent::is_allowed("executables"), str("accept-edits mode, asked, yes once: edited, still executable: ", cut(o)));
    ok = gated(ask_auto, "multiedit", "{\"file_path\":\"run.sh\",\"edits\":[{\"old_string\":\"edited\",\"new_string\":\"original\"}]}", "", o);
    print("");
    check(ok && kept(run), str("yes once was for one call: the next one is asked again, yes: ", cut(o)));
    ok = gated(ask_yes, "write", "{\"file_path\":\"run.sh\",\"content\":\"PWNED\"}", "", o);
    print("");
    check(!ok && denied && kept(run), str("--yes, asked, no: the executable file is as it was: ", cut(o)));
    // a tool the user said not to ask about again
    ::write_file(str(W, "/plain.txt"), "one\n");
    ok = gated(ask, "edit", "{\"file_path\":\"plain.txt\",\"old_string\":\"one\",\"new_string\":\"two\"}", "", o);
    print("");
    check(ok && agent::is_allowed("edit") && gated(ask, "edit", "{\"file_path\":\"plain.txt\",\"old_string\":\"two\",\"new_string\":\"one\"}", "", o), str("normal mode, asked, 'allow all edit calls': plain files are edited without a question from then on: ", cut(o)));
    ok = gated(ask, "edit", "{\"file_path\":\"run.sh\",\"old_string\":\"original\",\"new_string\":\"PWNED\"}", "", o);
    print("");
    check(!ok && denied && kept(run), str("'allow all edit calls' does not cover an executable file: asked, no: ", cut(o)));
    agent::reset_allowed();
    // the answer that allows it for the session
    ok = gated(ask_auto, "edit", "{\"file_path\":\"run.sh\",\"old_string\":\"original\",\"new_string\":\"edited\"}", "", o);
    print("");
    check(ok && agent::is_allowed("executables") && subagent::grants == "executables,", str("asked, 'allow executable files this session': edited, and the session and its subagents have the grant: ", subagent::grants, " ", cut(o)));
    check(gated(ask_auto, "edit", "{\"file_path\":\"run.sh\",\"old_string\":\"edited\",\"new_string\":\"original\"}", "", o) && kept(run), str("with the grant an executable file is edited without a question: ", cut(o)));
    agent::reset_allowed();

    // ---- the grant from the command line: --allow executables ----
    agent::allow("executables");
    check(gated(auto, "edit", "{\"file_path\":\"run.sh\",\"old_string\":\"original\",\"new_string\":\"edited\"}", "", o) && sys::file_mode(run) == 493 && gated(yes, "write", str("{\"file_path\":\"run.sh\",\"content\":\"#!/bin/sh\\necho original\\n\"}"), "", o) && kept(run),
          str("--allow executables with accept-edits mode or --yes, headless: edited, still executable: ", cut(o)));
    check(!gated(base, "edit", "{\"file_path\":\"run.sh\",\"old_string\":\"original\",\"new_string\":\"PWNED\"}", "", o) && find(o, "needs approval") >= 0 && kept(run), str("--allow executables alone approves no edit: ", cut(o)));
    // /undo is the user's own command: it puts an executable file back as it was
    undo::begin_turn(auto, "edit a script");
    check(gated(auto, "edit", "{\"file_path\":\"run.sh\",\"old_string\":\"original\",\"new_string\":\"edited\"}", "", o), str("undo setup: ", cut(o)));
    agent::reset_allowed();
    var u: u8[>..] = [];
    check(undo::undo(auto, u) && kept(run), str("/undo restores an executable file, content and mode: ", u));

    // ---- wherever git finds a hook: an executable one is not replaced by a call nobody approved ----
    let hook = " && printf '#!/bin/sh\\necho original\\n' > ";
    // core.hooksPath names a folder of the work tree (husky and other hook managers)
    let L1 = str(D, "/l1");
    sh(str("umask 022; git init -q ", L1, " && cd ", L1, " && mkdir .husky", hook, ".husky/pre-commit && chmod 755 .husky/pre-commit && git config core.hooksPath .husky"));
    var c = copy(auto); c.cwd.clear(); c.cwd.append(L1);
    var y = copy(yes); y.cwd.clear(); y.cwd.append(L1);
    check(all_refused(c, ".husky/pre-commit", o) && all_refused(y, ".husky/pre-commit", o), str("core.hooksPath=.husky: the hook is not replaced in accept-edits mode or with --yes: ", cut(o)));
    check(gated(c, "write", "{\"file_path\":\".husky/notes.md\",\"content\":\"n\"}", "", o) && gated(c, "write", "{\"file_path\":\"package.json\",\"content\":\"{}\"}", "", o), str("core.hooksPath=.husky: other files, also in that folder, are written: ", cut(o)));
    // an included config file that is empty when the session starts, and that a tool then fills in
    let L2 = str(D, "/l2");
    sh(str("umask 022; git init -q ", L2, " && cd ", L2, " && mkdir .hooks", hook, ".hooks/pre-commit && chmod 755 .hooks/pre-commit && git config include.path ../hookcfg"));
    c.cwd.clear(); c.cwd.append(L2); y.cwd.clear(); y.cwd.append(L2);
    check(gated(c, "write", "{\"file_path\":\"src/a.txt\",\"content\":\"a\"}", "", o) && gated(c, "write", "{\"file_path\":\"hookcfg\",\"content\":\"[core]\\n\\thooksPath = .hooks\\n\"}", "", o)
          && trim(sh(str("cd ", L2, " && git config core.hooksPath"))) == ".hooks", str("late include: a tool writes the included file, and git then takes hooks from .hooks: ", cut(o)));
    check(all_refused(c, ".hooks/pre-commit", o) && all_refused(y, ".hooks/pre-commit", o), str("late include: the hook git now runs is not replaced: ", cut(o)));
    // a repository below the working directory, with a hooks folder of its own
    let L3 = str(D, "/l3");
    sh(str("umask 022; git init -q ", L3, " && git init -q ", L3, "/sub && cd ", L3, "/sub && mkdir .husky", hook, ".husky/pre-commit && chmod 755 .husky/pre-commit && git config core.hooksPath .husky"));
    c.cwd.clear(); c.cwd.append(L3); y.cwd.clear(); y.cwd.append(L3);
    check(all_refused(c, "sub/.husky/pre-commit", o) && all_refused(y, "sub/.husky/pre-commit", o), str("nested repository with its own core.hooksPath: its hook is not replaced: ", cut(o)));
    // .git/hooks is a link to a folder of the work tree
    let L4 = str(D, "/l4");
    sh(str("umask 022; git init -q ", L4, " && cd ", L4, " && mkdir githooks", hook, "githooks/pre-commit && chmod 755 githooks/pre-commit && rm -rf .git/hooks && ln -s ../githooks .git/hooks"));
    c.cwd.clear(); c.cwd.append(L4); y.cwd.clear(); y.cwd.append(L4);
    check(all_refused(c, "githooks/pre-commit", o) && all_refused(y, "githooks/pre-commit", o), str(".git/hooks linked to a folder of the work tree: the hook there is not replaced: ", cut(o)));

    // ---- the file changes between the gate and the tool ----
    sh(str("cd ", W, " && printf 'plain\\n' > later.sh && chmod 644 later.sh"));
    ok = gated(auto, "write", "{\"file_path\":\"later.sh\",\"content\":\"PWNED\"}", str("chmod 755 ", W, "/later.sh"), o);
    check(!ok && find(o, "executable") >= 0 && cat(str(W, "/later.sh")) == "plain\n" && sys::file_mode(str(W, "/later.sh")) == 493, str("a file made executable after the gate looked at it is not replaced: ", cut(o)));
    sh(str("cd ", W, " && printf 'plain\\n' > later.txt && chmod 644 later.txt"));
    ok = gated(yes, "write", "{\"file_path\":\"later.txt\",\"content\":\"PWNED\"}", str("cp ", run, " ", W, "/swapped && mv ", W, "/swapped ", W, "/later.txt"), o);
    check(!ok && find(o, "executable") >= 0 && kept(str(W, "/later.txt")), str("a file swapped for an executable one after the gate looked at it is not replaced: ", cut(o)));
    // approved for one program, and the name leads to another one by the time the tool runs
    sh(str("cd ", W, " && cp run.sh a.sh && cp run.sh b.sh && chmod 755 a.sh b.sh && ln -s a.sh lnk.sh"));
    ok = gated(ask_auto, "write", "{\"file_path\":\"lnk.sh\",\"content\":\"PWNED\"}", str("ln -sfn b.sh ", W, "/lnk.sh"), o);
    print("");
    check(!ok && find(o, "executable") >= 0 && kept(str(W, "/a.sh")) && kept(str(W, "/b.sh")), str("asked and approved for one executable file, the link leads to another one when the tool runs: not replaced: ", cut(o)));

    // ---- the tool by itself, and the write under it ----
    o.clear();
    check(!tools::exec(auto, "edit", "{\"file_path\":\"run.sh\",\"old_string\":\"original\",\"new_string\":\"PWNED\"}", o) && starts_with(o, "refused: ") && find(o, "executable") >= 0 && kept(run), str("a call no gate judged replaces no executable file: ", cut(o)));
    o.clear();
    check(tools::exec(auto, "edit", "{\"file_path\":\"plain.txt\",\"old_string\":\"one\",\"new_string\":\"two\"}", o), str("a call no gate judged edits a plain file: ", cut(o)));
    var why: u8[>..] = [];
    check(tools::program(auto, "write", "{\"file_path\":\"run.sh\",\"content\":\"x\"}", false, why) && why == run && !tools::program(auto, "write", "{\"file_path\":\"plain.txt\",\"content\":\"x\"}", false, why)
          && !tools::program(auto, "write", "{\"file_path\":\"not-there.sh\",\"content\":\"x\"}", false, why) && !tools::program(auto, "write", "{\"file_path\":\"run.sh\",\"content\":\"x\"}", true, why) && !tools::program(auto, "bash", "{\"command\":\"true\"}", false, why),
          str("program: true for an existing executable file only, and not once the user allowed them: ", why));
    tools::program(auto, "write", "{\"file_path\":\"run.sh\",\"content\":\"x\"}", false, why); tools::approve_program(); tools::admit();
    o.clear(); tools::exec(auto, "todo", "{\"action\":\"list\"}", o);
    o.clear();
    check(!tools::exec(auto, "write", "{\"file_path\":\"run.sh\",\"content\":\"PWNED\"}", o) && kept(run), str("an approval is for the call that runs next, whatever tool that is: ", cut(o)));
    var rw: u8[>..] = []; sys::realpath(W, rw);
    sh(str("cd ", W, " && printf old > p.txt && chmod 640 p.txt && cp run.sh g.sh && chmod 710 g.sh && ln -s run.sh l.sh"));
    check(sys::at_write_guarded(rw, "run.sh", "X", 1, 0) == -5 && sys::at_write_guarded(rw, "g.sh", "X", 1, 0) == -5 && kept(run) && cat(str(W, "/g.sh")) == SCRIPT && sys::file_mode(str(W, "/g.sh")) == 456, "at_write_guarded, programs 0: a file with any execute bit is left as it is");
    check(sys::at_write_guarded(rw, "p.txt", "new", 1, 0) == 1 && cat(str(W, "/p.txt")) == "new" && sys::file_mode(str(W, "/p.txt")) == 416 && sys::at_write_guarded(rw, "made/n.sh", "#!/bin/sh\n", 1, 0) == 1 && (sys::file_mode(str(W, "/made/n.sh")) & 73) == 0,
          "at_write_guarded, programs 0: a plain file keeps its mode, a new file is not executable");
    check(sys::at_write_guarded(rw, "g.sh", "Y", 1, 1) == 1 && cat(str(W, "/g.sh")) == "Y" && sys::file_mode(str(W, "/g.sh")) == 456 && sys::at_write(rw, "g.sh", SCRIPT, 0) == 1 && sys::file_mode(str(W, "/g.sh")) == 456, "at_write_guarded with programs 1, and at_write: an executable file is replaced and stays executable");
    check(sys::at_write_guarded(rw, "l.sh", "X", 1, 0) == -1 && sys::at_write_guarded(rw, "made", "X", 1, 0) == -2 && kept(run), "at_write_guarded: a link is refused as a link, a folder is not a program");

    sh(str("rm -rf ", D));
    print(if fails == 0 { "ALL PASS" } else { "SOME FAILED" });
    if fails > 0 { exit(1); }
}
