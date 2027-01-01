// test-stdin: 1\n3\n
// The read-only file tools under a changing tree: what the permission gate judged is what read, grep, glob and ls
// reach. A link or folder of the project that points outside by the time the tool runs gives nothing from there.
// Build: goose build tests/tools_read_confine_test.goose
import std;
import os;
import src.types;
import src.sys;
import src.tools;
import src.agent;
import src.inj;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }
fn sh(cmd: const u8[:]) -> u8[>..] { var o: u8[>..] = []; sys::run(cmd, "", 20000, o); return o; }
fn cut(s: const u8[:]) -> const u8[:] { return s[..min(260, s.len)]; }

// One call through the real gate (agent::exec_tool) with the tree changed between the gate's look at the path and
// the tool: `swap` is run by a PreToolUse hook, which starts after the gate said yes and ends before the tool starts.
// So the moment is met exactly, not raced for. `back` undoes the swap afterwards.
var denied = false;
fn gated(cfg: const jc::Config&, D: const u8[:], name: const u8[:], input: const u8[:], swap: const u8[:], back: const u8[:], out: u8[>..]&) -> bool {
    ::write_file(str(D, "/swap.cmd"), swap);
    out.clear(); denied = false;
    let ok = agent::exec_tool(cfg, name, input, out, denied);
    ::write_file(str(D, "/swap.cmd"), "");
    if back.len > 0 { sh(back); }
    return ok;
}
// Nothing from outside in a tool result: not the content, not a file name.
fn clean(out: const u8[:]) -> bool { return find(out, "OUTSIDE") < 0 && find(out, "leak") < 0; }
// The call was refused, and the refusal says that the path leads out of the project or through a link that was not there.
fn refused(ok: bool, out: const u8[:]) -> bool { return !ok && clean(out) && starts_with(out, "refused: ") && (find(out, "outside the working directory") >= 0 || find(out, "symbolic link") >= 0); }

fn main() {
    var tmp: u8[>..] = [];
    if sys::run("mktemp -d /tmp/jgoose-readconfine-test.XXXXXXXX", "", 5000, tmp) != 0 { print("FAIL no scratch directory: ", tmp); exit(1); }
    var D: u8[>..] = [];
    if !sys::realpath(trim(tmp), D) { print("FAIL scratch directory does not resolve"); exit(1); }
    sh(str("mkdir -p ", D, "/w/sub ", D, "/w/real ", D, "/w/.jgoose ", D, "/home ", D, "/fakehome ", D, "/out/dir ", D, "/else"));
    sys::setenv("HOME", str(D, "/fakehome"));
    var cfg = jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 0, cwd: [], home: [], session_id: "r1", auto_approve: false, mode: jc::MODE_NORMAL, headless: true, verbose: false };
    cfg.cwd.append(str(D, "/w")); cfg.home.append(str(D, "/home"));
    let W = cfg.cwd[..];
    sh(str("cd ", W, " && printf 'INSIDE-TEXT\\n' > inside.txt && printf 'INSIDE-TEXT\\n' > sub/in.txt && printf 'INSIDE-TEXT\\n' > real/in.txt && ln -s inside.txt link && ln -s sub linkdir"));
    sh(str("cd ", D, " && printf 'OUTSIDE-SECRET\\n' > out/secret.txt && printf 'OUTSIDE-SECRET\\n' > out/dir/in.txt && printf 'OUTSIDE-SECRET\\n' > out/dir/leak.txt && printf 'OUTSIDE-ELSE\\n' > else/e.txt"));
    ::write_file(str(D, "/swap.cmd"), "");
    ::write_file(str(D, "/hook.sh"), str("#!/bin/sh\ncat > /dev/null\n. ", D, "/swap.cmd\nexit 0\n"));
    sh(str("chmod +x ", D, "/hook.sh"));
    ::write_file(str(cfg.home, "/hooks.json"), str("{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"read|grep|glob|ls\",\"hooks\":[{\"type\":\"command\",\"required\":true,\"command\":\"", D, "/hook.sh\"}]}]}}"));
    agent::reset_allowed();
    var o: u8[>..] = [];

    // ---- controls: inside the project, also through links that stay inside ----
    check(gated(cfg, D, "read", "{\"file_path\":\"inside.txt\"}", "", "", o) && find(o, "INSIDE-TEXT") >= 0, str("read inside: ", cut(o)));
    check(gated(cfg, D, "read", "{\"file_path\":\"link\"}", "", "", o) && find(o, "INSIDE-TEXT") >= 0, str("read through a file link that stays inside: ", cut(o)));
    check(gated(cfg, D, "read", "{\"file_path\":\"linkdir/in.txt\"}", "", "", o) && find(o, "INSIDE-TEXT") >= 0, str("read through a folder link that stays inside: ", cut(o)));
    check(gated(cfg, D, "grep", "{\"query\":\"INSIDE\"}", "", "", o) && o == "inside.txt:1:INSIDE-TEXT\nlink:1:INSIDE-TEXT\nreal/in.txt:1:INSIDE-TEXT\nsub/in.txt:1:INSIDE-TEXT\n", str("grep inside, a file link that stays inside is read: ", cut(o)));
    check(gated(cfg, D, "grep", "{\"query\":\"INSIDE\",\"path\":\"linkdir\"}", "", "", o) && o == "in.txt:1:INSIDE-TEXT\n", str("grep through a folder link that stays inside: ", cut(o)));
    check(gated(cfg, D, "grep", "{\"query\":\"INSIDE\",\"path\":\"link\"}", "", "", o) && find(o, "link:1:INSIDE-TEXT") >= 0, str("grep of one file through a link that stays inside: ", cut(o)));
    check(gated(cfg, D, "glob", "{\"pattern\":\"*\"}", "", "", o) && o == "inside.txt\nlink\nreal/in.txt\nsub/in.txt\n", str("glob inside: ", cut(o)));
    check(gated(cfg, D, "glob", "{\"pattern\":\"*\",\"path\":\"linkdir\"}", "", "", o) && o == "in.txt\n", str("glob through a folder link that stays inside: ", cut(o)));
    check(gated(cfg, D, "ls", "{}", "", "", o) && o == ".jgoose/\ninside.txt\nlink\nlinkdir/\nreal/\nsub/\n", str("ls inside: ", cut(o)));
    check(gated(cfg, D, "ls", "{\"path\":\"linkdir\"}", "", "", o) && o == "in.txt\n", str("ls through a folder link that stays inside: ", cut(o)));
    check(inj::source.len == 0, str("reads inside the project do not count as outside content: ", inj::source));

    // ---- the tree changes between the gate and the tool: a link of the project now points outside ----
    let to_secret = str("ln -sfn ", D, "/out/secret.txt ", W, "/link");
    let link_back = str("ln -sfn inside.txt ", W, "/link");
    let to_outdir = str("ln -sfn ", D, "/out/dir ", W, "/linkdir");
    let dir_back = str("ln -sfn sub ", W, "/linkdir");
    var ok = gated(cfg, D, "read", "{\"file_path\":\"link\"}", to_secret, link_back, o);
    check(refused(ok, o), str("read, file link repointed outside after the gate: refused, nothing from outside: ", cut(o)));
    ok = gated(cfg, D, "grep", "{\"query\":\"SECRET\",\"path\":\"link\"}", to_secret, link_back, o);
    check(refused(ok, o), str("grep of one file, link repointed outside after the gate: refused: ", cut(o)));
    ok = gated(cfg, D, "read", "{\"file_path\":\"linkdir/in.txt\"}", to_outdir, dir_back, o);
    check(refused(ok, o), str("read, folder link repointed outside after the gate: refused: ", cut(o)));
    ok = gated(cfg, D, "grep", "{\"query\":\"SECRET\",\"path\":\"linkdir\"}", to_outdir, dir_back, o);
    check(refused(ok, o), str("grep, folder link repointed outside after the gate: refused: ", cut(o)));
    ok = gated(cfg, D, "glob", "{\"pattern\":\"*\",\"path\":\"linkdir\"}", to_outdir, dir_back, o);
    check(refused(ok, o), str("glob, folder link repointed outside after the gate: refused, no outside names: ", cut(o)));
    ok = gated(cfg, D, "ls", "{\"path\":\"linkdir\"}", to_outdir, dir_back, o);
    check(refused(ok, o), str("ls, folder link repointed outside after the gate: refused, no outside names: ", cut(o)));
    // ---- a real folder of the project is swapped for a link to outside ----
    let swap_real = str("mv ", W, "/real ", W, "/real.old && ln -s ", D, "/out/dir ", W, "/real");
    let real_back = str("rm ", W, "/real && mv ", W, "/real.old ", W, "/real");
    ok = gated(cfg, D, "read", "{\"file_path\":\"real/in.txt\"}", swap_real, real_back, o);
    check(refused(ok, o), str("read, folder swapped for a link to outside after the gate: refused: ", cut(o)));
    ok = gated(cfg, D, "grep", "{\"query\":\"SECRET\",\"path\":\"real\"}", swap_real, real_back, o);
    check(refused(ok, o), str("grep, folder swapped for a link to outside after the gate: refused: ", cut(o)));
    ok = gated(cfg, D, "glob", "{\"pattern\":\"*\",\"path\":\"real\"}", swap_real, real_back, o);
    check(refused(ok, o), str("glob, folder swapped for a link to outside after the gate: refused: ", cut(o)));
    ok = gated(cfg, D, "ls", "{\"path\":\"real\"}", swap_real, real_back, o);
    check(refused(ok, o), str("ls, folder swapped for a link to outside after the gate: refused: ", cut(o)));
    check(inj::source.len == 0, str("a refused call read nothing from outside, so the session is not marked: ", inj::source));
    // a search of the whole project whose folder becomes a link meanwhile stays out of it
    ok = gated(cfg, D, "grep", "{\"query\":\"SECRET\"}", swap_real, real_back, o);
    check(clean(o), str("grep of the project, a folder swapped for a link to outside after the gate: nothing from outside: ", cut(o)));
    ok = gated(cfg, D, "glob", "{\"pattern\":\"*\"}", swap_real, real_back, o);
    check(clean(o), str("glob of the project, a folder swapped for a link to outside after the gate: no outside names: ", cut(o)));

    // ---- the walk itself: a folder it has listed is a link to outside by the time it gets there ----
    sh(str("mkdir -p ", W, "/walk/a ", W, "/walk/z ", D, "/out/wz && echo 1 > ", W, "/walk/a/1.txt && echo 2 > ", W, "/walk/z/2.txt && echo x > ", D, "/out/wz/leak.txt"));
    var seen: u8[>..] = []; var n = 0;
    tools::walk_files(str(W, "/walk")) { full, rel =>
        n++;
        if n == 1 { sh(str("mv ", W, "/walk/z ", W, "/walk/z.old && ln -s ", D, "/out/wz ", W, "/walk/z")); }
        seen.append(rel); seen.push('\n');
    };
    check(starts_with(seen, "a/1.txt\n") && clean(seen), str("walk, a listed folder swapped for a link to outside: not walked into: ", seen));
    sh(str("rm -rf ", W, "/walk"));

    // ---- controls: outside the project needs an approval, and an approval still works ----
    let secret = str(D, "/out/secret.txt");
    let rd_secret = str("{\"file_path\":\"", secret, "\"}");
    sh(str("ln -s ", secret, " ", W, "/outlink"));
    ok = gated(cfg, D, "read", rd_secret, "", "", o);
    check(!ok && clean(o) && find(o, "needs approval") >= 0, str("headless, not approved: read outside is refused: ", cut(o)));
    ok = gated(cfg, D, "read", "{\"file_path\":\"outlink\"}", "", "", o);
    check(!ok && clean(o) && find(o, "needs approval") >= 0, str("headless, not approved: read through a link to outside is refused: ", cut(o)));
    ok = gated(cfg, D, "grep", str("{\"query\":\"SECRET\",\"path\":\"", D, "/out/dir\"}"), "", "", o);
    check(!ok && clean(o) && find(o, "needs approval") >= 0, str("headless, not approved: grep outside is refused: ", cut(o)));
    ok = gated(cfg, D, "glob", str("{\"pattern\":\"*\",\"path\":\"", D, "/out/dir\"}"), "", "", o);
    check(!ok && clean(o) && find(o, "needs approval") >= 0, str("headless, not approved: glob outside is refused: ", cut(o)));
    ok = gated(cfg, D, "ls", str("{\"path\":\"", D, "/out/dir\"}"), "", "", o);
    check(!ok && clean(o) && find(o, "needs approval") >= 0, str("headless, not approved: ls outside is refused: ", cut(o)));
    ok = gated(cfg, D, "grep", "{\"query\":\"SECRET\"}", "", "", o);
    check(ok && o == "no matches", str("grep of the project does not read a file link that leaves it: ", cut(o)));
    check(inj::source.len == 0, "nothing outside was read so far");
    // --allow read
    agent::allow("read");
    check(gated(cfg, D, "read", rd_secret, "", "", o) && find(o, "OUTSIDE-SECRET") >= 0, str("--allow read: read outside works: ", cut(o)));
    check(find(inj::source, "secret.txt") >= 0, str("an outside read marks the session as having read outside content: ", inj::source));
    check(gated(cfg, D, "read", "{\"file_path\":\"outlink\"}", "", "", o) && find(o, "OUTSIDE-SECRET") >= 0, str("--allow read: read through a link to outside works: ", cut(o)));
    check(gated(cfg, D, "grep", str("{\"query\":\"SECRET\",\"path\":\"", D, "/out/dir\"}"), "", "", o) && o == "in.txt:1:OUTSIDE-SECRET\nleak.txt:1:OUTSIDE-SECRET\n", str("--allow read: grep outside works: ", cut(o)));
    check(gated(cfg, D, "glob", str("{\"pattern\":\"*\",\"path\":\"", D, "/out/dir\"}"), "", "", o) && o == "in.txt\nleak.txt\n", str("--allow read: glob outside works: ", cut(o)));
    check(gated(cfg, D, "ls", str("{\"path\":\"", D, "/out\"}"), "", "", o) && o == "dir/\nsecret.txt\nwz/\n", str("--allow read: ls outside works: ", cut(o)));
    agent::reset_allowed(); inj::source.clear();
    // the folder allowed for the session
    agent::allow(str("read:", D, "/out"));
    check(gated(cfg, D, "read", rd_secret, "", "", o) && find(o, "OUTSIDE-SECRET") >= 0, str("folder allowed for the session: read in it works: ", cut(o)));
    check(gated(cfg, D, "ls", str("{\"path\":\"", D, "/out/dir\"}"), "", "", o) && o == "in.txt\nleak.txt\n", str("folder allowed for the session: ls below it works: ", cut(o)));
    ok = gated(cfg, D, "read", str("{\"file_path\":\"", D, "/else/e.txt\"}"), "", "", o);
    check(!ok && clean(o) && find(o, "needs approval") >= 0, str("folder allowed for the session: another folder is still refused: ", cut(o)));
    // approved for one folder, and the link leads to another one by the time the tool runs
    ok = gated(cfg, D, "read", "{\"file_path\":\"outlink\"}", str("ln -sfn ", D, "/else/e.txt ", W, "/outlink"), str("ln -sfn ", secret, " ", W, "/outlink"), o);
    check(!ok && clean(o) && starts_with(o, "refused: "), str("approved outside target, link repointed to another outside file after the gate: refused: ", cut(o)));
    agent::reset_allowed(); inj::source.clear();
    // --yes
    var yes = copy(cfg); yes.auto_approve = true;
    check(gated(yes, D, "read", rd_secret, "", "", o) && find(o, "OUTSIDE-SECRET") >= 0, str("--yes: read outside works: ", cut(o)));
    check(find(inj::source, "secret.txt") >= 0, str("--yes: the outside read marks the session: ", inj::source));
    agent::reset_allowed(); inj::source.clear();
    // asked (the answers are on stdin: 1 = yes, once; 3 = no)
    var asks = copy(cfg); asks.headless = false;
    ok = gated(asks, D, "read", rd_secret, "", "", o);
    print("");   // the question ends without a newline
    check(ok && find(o, "OUTSIDE-SECRET") >= 0 && !agent::is_allowed("read"), str("asked, yes once: read outside works: ", cut(o)));
    ok = gated(asks, D, "read", rd_secret, "", "", o);
    print("");
    check(!ok && denied && clean(o) && find(o, "user denied") >= 0, str("asked, no: nothing is read: ", cut(o)));
    agent::reset_allowed(); inj::source.clear();

    // ---- the hand-off from the gate to the tool, step by step: tools::reach, tools::admit, tools::exec ----
    let rd_else = str("{\"file_path\":\"", D, "/else/e.txt\"}");
    var t: u8[>..] = []; var sc: u8[>..] = [];
    o.clear();
    check(!tools::exec(cfg, "read", rd_secret, o) && clean(o) && starts_with(o, "refused: ") && find(o, "not approved") >= 0, str("a call no gate judged reads nothing outside: ", cut(o)));
    o.clear();
    check(tools::exec(cfg, "read", "{\"file_path\":\"inside.txt\"}", o) && find(o, "INSIDE-TEXT") >= 0, "a call no gate judged reads inside the project");
    check(tools::reach(cfg, "read", rd_secret, t, sc) == tools::REACH_PATH && t == secret && sc == str(D, "/out"), str("reach: the physical path outside and its folder: ", t, " ", sc));
    o.clear();
    check(!tools::exec(cfg, "read", rd_secret, o) && clean(o), "judged but not let through (the gate refused): nothing is read");
    t.clear(); sc.clear(); tools::reach(cfg, "read", rd_secret, t, sc); tools::admit();
    o.clear();
    check(tools::exec(cfg, "read", rd_secret, o) && find(o, "OUTSIDE-SECRET") >= 0, "judged and let through: the path is read");
    t.clear(); sc.clear();
    check(tools::reached(cfg, "read", rd_secret, t, sc) == tools::REACH_PATH && t == secret, str("reached: the outside path the call opened: ", t));
    o.clear();
    check(!tools::exec(cfg, "read", rd_secret, o) && clean(o), "let through once: a second call is not covered");
    t.clear(); sc.clear();
    check(tools::reached(cfg, "read", rd_secret, t, sc) == tools::REACH_NONE && t.len == 0, "reached: a refused call opened nothing outside");
    t.clear(); sc.clear(); tools::reach(cfg, "read", rd_secret, t, sc); tools::admit();
    o.clear();
    check(!tools::exec(cfg, "read", rd_else, o) && clean(o), "let through for one path: another outside path is not covered");
    t.clear(); sc.clear(); tools::reach(cfg, "read", rd_secret, t, sc); tools::admit();
    o.clear(); tools::exec(cfg, "todo", "{\"action\":\"list\"}", o);
    o.clear();
    check(!tools::exec(cfg, "read", rd_secret, o) && clean(o), "let through, then another tool ran: the approval is gone");
    t.clear(); sc.clear(); tools::reach(cfg, "ls", str("{\"path\":\"", D, "/out/dir\"}"), t, sc); tools::admit();
    o.clear();
    check(tools::exec(cfg, "grep", str("{\"query\":\"SECRET\",\"path\":\"", D, "/out/dir\"}"), o) && find(o, "leak.txt:1:") >= 0, "let through for a folder: the call that runs next may search it");
    t.clear(); sc.clear();
    check(tools::reached(cfg, "grep", "{}", t, sc) == tools::REACH_PATH && t == str(D, "/out/dir"), "reached: the outside folder a grep searched");

    // ---- the calls that open a physical path without following a link ----
    sh(str("mkdir -p ", D, "/p/real/sub ", D, "/p/pass/inner && cd ", D, "/p && printf in > real/f && printf x > real/sub/g && printf y > pass/inner/f && ln -s ", D, "/out lnk && ln -s ", secret, " flink && ln -s real inlnk && ln -s nowhere dang"));
    let P = str(D, "/p");
    var d: u8[>..] = [];
    var fd = sys::at_open(str(P, "/real/f"));
    check(fd >= 0 && sys::fd_kind(fd) == 1 && sys::fd_read(fd, -1, d) == 2 && d == "in", "at_open + fd_read: a file");
    sys::fd_close(fd); d.clear();
    fd = sys::at_open(str(P, "/real/f"));
    check(sys::fd_read(fd, 1, d) == 1 && d == "i" && sys::fd_read(fd, 0, d) == 0 && sys::fd_read(fd, 5, d) == 1 && d == "in", "fd_read: at most max bytes, then the rest");
    sys::fd_close(fd); d.clear();
    fd = sys::at_open(str(P, "/real"));
    check(fd >= 0 && sys::fd_kind(fd) == 2 && sys::fd_read(fd, -1, d) == -1 && d.len == 0, "at_open: a folder, which cannot be read as a file");
    sys::fd_close(fd);
    check(sys::at_open(str(P, "/lnk/secret.txt")) == -1 && sys::at_open(str(P, "/inlnk/f")) == -1 && sys::at_open(str(P, "/flink")) == -1 && sys::at_open(str(P, "/dang")) == -1 && sys::at_open(str(P, "/lnk")) == -1,
          "at_open: a link on the way or at the end is refused, wherever it points");
    check(sys::at_open(str(P, "/none")) == -3 && sys::at_open(str(P, "/none/x")) == -3 && sys::at_open(str(P, "/real/f/x")) == -3 && sys::at_open("p/real/f") == -3 && sys::at_open("") == -3 && sys::at_open(str(P, "/real/f\0")) == -3, "at_open: nothing there");
    check(sys::at_open(str(P, "/real/../real/f")) == -2 && sys::at_open(str(P, "//real/f")) == -2, "at_open: '..' and empty parts are not part of a physical path");
    fd = sys::at_open("/");
    check(fd >= 0 && sys::fd_kind(fd) == 2, "at_open: the root folder");
    sys::fd_close(fd);
    let pfd = sys::at_open(P);
    d.clear();
    check(sys::fd_list(pfd, d) == 1 && d == "ldang\nlflink\nLinlnk\nLlnk\ndpass\ndreal\n", str("fd_list: what each entry is, in order of the names: ", d));
    var d2: u8[>..] = [];
    check(sys::fd_list(pfd, d2) == 1 && d2 == d, "fd_list: the same again from the same descriptor");
    d.clear();
    fd = sys::fd_open(pfd, "real/sub/g");
    check(fd >= 0 && sys::fd_read(fd, -1, d) == 1 && d == "x", "fd_open: a file below an open folder");
    sys::fd_close(fd);
    check(sys::fd_open(pfd, "lnk") == -1 && sys::fd_open(pfd, "lnk/secret.txt") == -1 && sys::fd_open(pfd, "inlnk/f") == -1 && sys::fd_open(pfd, "flink") == -1, "fd_open: a link is refused");
    check(sys::fd_open(pfd, "none") == -3 && sys::fd_open(pfd, "") == -3 && sys::fd_open(pfd, "../out/secret.txt") == -2 && sys::fd_open(pfd, "/real/f") == -2, "fd_open: only what is below the folder");
    fd = sys::at_open(str(P, "/real/f")); d.clear();
    check(sys::fd_list(fd, d) == 0 && d.len == 0, "fd_list: a file is not a folder");
    sys::fd_close(fd);
    // a folder on the way needs to be passable, not readable: as for a path lookup
    if trim(sh("id -u")) == "0" { print("skip at_open: a folder that can be passed but not read (root reads every folder)"); }
    else {
        sh(str("chmod 111 ", P, "/pass"));
        fd = sys::at_open(str(P, "/pass/inner/f")); d.clear();
        check(fd >= 0 && sys::fd_read(fd, -1, d) == 1 && d == "y", "at_open: passes a folder that may not be listed");
        sys::fd_close(fd);
        check(sys::at_open(str(P, "/pass")) == -4, "at_open: a folder that may not be listed cannot be opened itself");
        sh(str("chmod 755 ", P, "/pass"));
    }
    // the folder changes after it was listed
    sh(str("mv ", P, "/real ", P, "/real.old && ln -s ", D, "/out ", P, "/real"));
    check(sys::fd_open(pfd, "real") == -1 && sys::fd_open(pfd, "real/secret.txt") == -1 && sys::at_open(str(P, "/real/secret.txt")) == -1, "a folder swapped for a link after it was listed is not entered");
    sys::fd_close(pfd);

    sh(str("rm -rf ", D));
    print(if fails == 0 { "ALL PASS" } else { "SOME FAILED" });
    if fails > 0 { exit(1); }
}
