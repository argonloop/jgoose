// /try and /compare: run 2-4 approaches as headless child jgoose processes in separate git worktrees,
// then inspect, keep (merge) or drop them. OWNER: sessions lane (O7).
// Layout under the repo top level: .jgoose-try/state, .jgoose-try/<n>/ (worktree on branch jgoose-try/<n>),
// .jgoose-try/<n>.prompt|.json|.err. .jgoose-try/ has a .gitignore of its own, so it never dirties the repo.
namespace brtry;
import std;
import os;
import json;
import src.types;
import src.sys;
import src.ui;
import src.sandbox;
import src.proof;
import src.gitinfo;
import src.inj;
import src.mcp_rpc;

let DIR = ".jgoose-try";

// Splits "a | b | c" into trimmed approaches. Returns "" on success, else an error message.
fn parse_approaches(arg: const u8[:], out: const u8[:][>..]&) -> u8[>..] {
    for p in split(arg, '|') { let t = trim(p); if t.len > 0 { out.push(t); } }
    if out.len < 2 || out.len > 4 { var e: u8[>..] = []; e.append("usage: /try <approach A> | <approach B> [| C | D]  (2-4 approaches)"); return e; }
    var ok: u8[>..] = []; return ok;
}

// Single-quoted shell word.
fn sq(s: const u8[:], out: u8[>..]&) { mcprpc::shell_quote(out, s); }

// Every git here goes through gitinfo::cmd, which runs no program that the repository names.
fn git(cwd: const u8[:], args: const u8[:], out: u8[>..]&) -> i32 {
    return sys::run(str(gitinfo::cmd(cwd), args), cwd, 120000, out);
}

// git for a worktree whose files nobody looked at: names its git dir instead of trusting the .git file in there.
fn git_in(gd: const u8[:], wt: const u8[:], args: const u8[:], out: u8[>..]&) -> i32 {
    return sys::run(str(gitinfo::cmd_in(gd, wt), args), wt, 120000, out);
}
// Stages every change there, without `git add -A` (gitinfo::add_all).
fn add_all(gd: const u8[:], wt: const u8[:], out: u8[>..]&) -> i32 {
    return sys::run(gitinfo::add_all(gitinfo::cmd_in(gd, wt)), wt, 120000, out);
}
// Git runs filter programs when it adds files. The ones of the repository's own config are off (gitinfo::cmd), but one of
// the user's config like "sh ./clean.sh" is still a project file that the run could have edited. name = the first filter
// that is left. Only the exact commands that git-lfs installs are known to be safe, and only without extensions, which
// are programs git-lfs runs itself. Empty: safe to add and commit.
fn own_filter(gd: const u8[:], wt: const u8[:], name: u8[>..]&) {
    var o: u8[>..] = [];
    git_in(gd, wt, "config -z --get-regexp '^(filter[.].*[.](clean|process)|lfs[.]extension[.].*)$'", o);
    var i = 0;
    each_split(o, 0) { e =>
        i++;
        let key, val, _v = split_once(e, '\n');
        // every value is listed, and the last one counts: an empty one from gitinfo::cmd means the filter is off
        var j = 0; var last = true;
        each_split(o, 0) { j++; let k, _w, _f = split_once(it, '\n'); if j > i && k == key { last = false; } };
        guard key.len > 0 && last && name.len == 0;
        if starts_with(key, "lfs.") || (val.len > 0 && !gitinfo::plain_lfs(val)) { name.append(key); }
    };
}
let AS_JGOOSE = "-c user.name=jgoose -c user.email=jgoose@localhost -c commit.gpgsign=false ";

// Repo top level of cwd, false if not a git repo.
fn toplevel(cwd: const u8[:], top: u8[>..]&) -> bool {
    var o: u8[>..] = [];
    guard git(cwd, "rev-parse --show-toplevel", o) == 0 else { return false; }
    top.append(trim(o));
    return top.len > 0;
}

fn dirty(top: const u8[:], what: u8[>..]&) -> bool {
    var o: u8[>..] = [];
    if git(top, str(gitinfo::STATUS, "--porcelain"), o) != 0 { what.append(str("git status failed: ", trim(o))); gitinfo::why(top, what); return true; }
    if trim(o).len > 0 { what.append(trim(o)); return true; }
    return false;
}

// Makes the scratch folder `name` below top for a run (/try, replay, improve). It must not be there yet in any form: a
// project can come with a folder of that name, with a link to a folder of the user's, or with links where the run's
// files go, and then the run would write there. A .gitignore of its own keeps the folder out of `git status`. Nothing
// is written in .git for that: .git/info/exclude came with the project too, and can be a link. False when something is
// in the way.
fn scratch(top: const u8[:], name: const u8[:]) -> bool {
    var none: u8[>..] = [];
    guard sys::at_read(top, name, none) == 0 && ::make_dir(str(top, "/", name)) else { return false; }
    return sys::at_write(top, str(name, "/.gitignore"), "*\n", 0) == 1;
}
// Writes the file `name` of the /try folder d. A run in one of its worktrees can have put a link in that place, so
// nothing is followed on the way: the file is replaced.
fn put(d: const u8[:], name: const u8[:], data: const u8[:]) {
    sys::at_write(d[..d.len - DIR.len - 1], str(DIR, "/", name), data, 0);
}

struct State { base: u8[..64], n: i64 }

fn state_path(top: const u8[:]) -> u8[>..] { return str(top, "/", DIR, "/state"); }

// The state file sits in the work tree, so a cloned repo can ship one, and base goes into a shell command.
fn is_commit(s: const u8[:]) -> bool { return gitinfo::is_commit(s); }

fn read_state(top: const u8[:], st: State&) -> bool {
    var t: u8[>..] = [];
    guard ::read_file(state_path(top), t) else { return false; }
    var got = 0;
    each_split(t, '\n') {
        let k, v, ok = split_once(it, ' ');
        guard ok;
        if k == "base" && is_commit(v) { st.base.clear(); st.base.append(v); got++; }
        else if k == "n" { let n, nok = parse_int(v); if nok { st.n = n; got++; } }
    };
    return got == 2 && st.n >= 1 && st.n <= 4;
}

// Last user text in history: the goal the approaches are for.
fn goal(history: const jc::Msg[:], out: u8[>..]&) {
    for m in history {
        guard m.role == jc::USER;
        for b in m.blocks { if b.kind == jc::TEXT { out.clear(); out.append(b.text); } }
    }
}

struct GitDir { p: u8[..1024] }   // empty = the worktree could not be made
struct Result { ok: bool, is_error: bool, untrusted: bool = false, cost: f64, text: u8[>..] }

fn read_result(path: const u8[:], r: Result&) {
    var t: u8[>..] = [];
    guard ::read_file(path, t) && trim(t).len > 0 else { return; }
    var rd = json::reader(t);
    var scratch: u8[>..] = [];
    json::each_member(rd) { k =>
        if k == "result" { scratch.clear(); r.text.append(json::read_string(rd, scratch)); }
        else if k == "is_error" { r.is_error = json::read_bool(rd); }
        else if k == "cost_usd" { r.cost = json::read_number(rd); }
        else if k == "untrusted" { r.untrusted = json::read_bool(rd); }
        else { json::skip(rd); }
    };
    r.ok = json::finish(rd);
}

// First line of the child's answer mentioning tests, if any.
fn tests_line(text: const u8[:], out: u8[>..]&) {
    var done = false;
    each_split(text, '\n') {
        guard !done;
        var low: u8[>..] = []; low.append(it); to_lower(low);
        if find(low, "test") >= 0 { ui::oneline(out, trim(it), 100); done = true; }
    };
}

// Exit code of the check in approach i, -1 when none ran.
fn check_result(top: const u8[:], i: i64) -> i64 {
    var t: u8[>..] = [];
    guard ::read_file(str(top, "/", DIR, "/", i, ".check"), t) else { return -1; }
    let c, _tip, _s = split_once(trim(t), ' ');
    let n, ok = parse_int(c);
    return if ok && n >= 0 { n } else { -1 };
}
// The check's verdict is about one commit. False when the branch has moved since.
fn still_checked(top: const u8[:], i: i64, id: u8[>..]&) -> bool {
    var t: u8[>..] = []; ::read_file(str(top, "/", DIR, "/", i, ".check"), t);
    let _c, tip, _s = split_once(trim(t), ' ');
    var now: u8[>..] = [];
    guard git(top, str("rev-parse --verify refs/heads/jgoose-try/", i), now) == 0 && tip.len > 0 && trim(now) == tip else { return false; }
    id.append(tip); return true;
}
// The cheapest approach that passed the check, 0 when there is none.
fn best(top: const u8[:], st: const State&) -> i64 {
    var b: i64 = 0; var cost = 0.0;
    for i in 1..st.n + 1 {
        guard check_result(top, i) == 0;
        var r = Result { .. };
        read_result(str(top, "/", DIR, "/", i, ".json"), r);
        if r.ok && (b == 0 || r.cost < cost) { b = i; cost = r.cost; }
    }
    return b;
}
// Runs the check in every worktree. The code there was written without anyone looking, so it is sandboxed like the runs were.
// False when the user cancelled.
fn run_checks(cfg: const jc::Config&, d: const u8[:], gds: const GitDir[:], check: const u8[:]) -> bool {
    let m = if sandbox::mode == sandbox::OFF && !sandbox::chosen { sandbox::ON } else { sandbox::mode };
    let old = sandbox::mode; let old_strict = sandbox::strict;
    var w: u8[>..] = []; var go = true; var i = 0;
    for gd in gds {
        i++;
        let wt = str(d, "/", i);
        sys::at_unlink(d[..d.len - DIR.len - 1], str(DIR, "/", i, ".check"));
        guard go && gd.p.len > 0 && ::is_dir(wt) && wt.len <= 1024;
        var r = Result { .. }; read_result(str(wt, ".json"), r);
        let wary = !inj::off && (!r.ok || r.untrusted || inj::active());   // what it read (unknown without a result) may have told it to change what the check runs
        var c2 = copy(cfg); c2.cwd.clear(); c2.cwd.append(wt);
        sandbox::strict = old_strict || wary;
        sandbox::apply(c2, m, w);
        if wary && !(sandbox::mode == sandbox::ON && sandbox::enforced && (sandbox::backend() != "bwrap" || !sandbox::host_socket(c2))) {
            if ui::choose(str("Approach ", i, " may have read untrusted content and the check is not contained by the sandbox. Run it?"), "Yes, run the check\nNo, skip it") != 0 { ui::info(str("approach ", i, ": check skipped")); continue; }
        }
        ui::info(str("checking approach ", i, ": ", check));
        var o: u8[>..] = [];
        let code = sys::run(check, wt, proof::CHECK_MS, o);
        gitinfo::forget();   // the check may have changed the config
        if sys::run_cancelled() != 0 { go = false; continue; }
        // What the check changed in tracked files belongs to the version that passed. New files do not: everything was
        // committed before, so they are the check's own output and the next run makes them again. The sandbox keeps the check away
        // from the repository, so this part runs outside it.
        sandbox::apply(cfg, sandbox::OFF, w);
        var ch: u8[>..] = []; var tip: u8[>..] = []; var saved = true;
        git_in(gd.p, wt, str(gitinfo::STATUS, "--porcelain --untracked-files=no"), ch);
        if trim(ch).len > 0 {
            ch.clear();
            saved = git_in(gd.p, wt, str(AS_JGOOSE, "commit -q -a --no-verify -m 'jgoose try ", i, ": changes made by the check'"), ch) == 0;
        }
        git_in(gd.p, wt, "rev-parse HEAD", tip);
        if !saved { put(d, str(i, ".unsaved"), ""); }
        put(d, str(i, ".check"), str(if saved { code } else { 1 }, " ", trim(tip), "\n"));
        put(d, str(i, ".check.out"), o);
    }
    sandbox::strict = old_strict;
    w.clear(); sandbox::apply(cfg, old, w);
    return go;
}

// True when approach i has changes that are only in its worktree: its branch says nothing about them.
fn refused(top: const u8[:], i: i64) -> bool { return ::file_exists(str(top, "/", DIR, "/", i, ".refused")); }

fn summary(top: const u8[:], st: const State&, out: u8[>..]&) {
    out.append(str("try base ", st.base[0..min(12, st.base.len)], ", ", st.n, " approaches\n"));
    var checked = false;
    for i in 1..st.n + 1 {
        var ap: u8[>..] = []; ::read_file(str(top, "/", DIR, "/", i, ".prompt.approach"), ap);
        var r = Result { .. };
        read_result(str(top, "/", DIR, "/", i, ".json"), r);
        let chk = check_result(top, i);
        let status = if !r.ok { "failed (no result)" } else if r.is_error { "error" } else { "done" };
        out.append(str("[", i, "] ")); ui::oneline(out, ap, 70); out.append(str("\n    status: ", status, "  cost: $"));
        format_flt(out, r.cost, 4);
        var stat: u8[>..] = [];
        git(top, str(gitinfo::DIFF, "--stat ", st.base, " jgoose-try/", i), stat);
        let lines = split(trim(stat), '\n');
        out.append("\n    changes: ");
        if refused(top, i) { out.append(str("not committed, see ", DIR, "/", i)); }
        else if lines.len == 0 || trim(stat).len == 0 { out.append("none"); } else { out.append(trim(lines[lines.len - 1])); }
        out.push('\n');
        if lines.len > 1 { for l in lines[0..lines.len - 1] { out.append(str("      ", trim(l), "\n")); } }
        var tl: u8[>..] = []; tests_line(r.text, tl);
        if tl.len > 0 { out.append(str("    tests: ", tl, "\n")); }
        if chk >= 0 { checked = true; out.append(str("    check: ", if chk == 0 { "passed" } else { "FAILED" }, "\n")); }
    }
    let b = best(top, st);
    if b > 0 { out.append(str("suggested: [", b, "], the cheapest that passed the check (/compare keep best)\n")); }
    else if checked { out.append("no approach passed the check\n"); }
    out.append("/compare <n> shows a diff, /compare keep <n> merges it, /compare drop discards all");
}

// --check "cmd" in front of the approaches; without it the /until check is used.
fn take_check(arg: const u8[:], check: u8[>..]&) -> const u8[:] {
    let t = trim(arg);
    guard starts_with(t, "--check ") else { check.append(proof::check); return t; }
    let r = trim(t[8..]);
    if r.len > 1 && (r[0] == '"' || r[0] == '\'') {
        for i in 1..r.len { if r[i] == r[0] { check.append(r[1..i]); return r[i + 1..]; } }
    }
    let a, b, _f = split_once(r, ' ');
    check.append(a); return b;
}

fn run_try(cfg: const jc::Config&, history: const jc::Msg[:], arg0: const u8[:]) {
    var check: u8[>..] = [];
    let arg = take_check(arg0, check);
    var aps: const u8[:][>..] = [];
    let perr = parse_approaches(arg, aps);
    guard perr.len == 0 else { ui::error(perr); return; }
    var top: u8[>..] = [];
    guard toplevel(cfg.cwd, top) else { ui::error("/try needs a git repository"); return; }
    var st = State { base: [], n: 0 };
    guard !read_state(top, st) else { ui::error("a /try is already pending: /compare keep <n> or /compare drop first"); return; }
    var why: u8[>..] = [];
    guard !dirty(top, why) else { ui::error(str("/try needs a clean worktree (commit or stash first):\n", why)); return; }
    var head: u8[>..] = [];
    guard git(top, "rev-parse HEAD", head) == 0 else { ui::error("/try needs at least one commit"); return; }
    let base = trim(head);
    let d = str(top, "/", DIR);
    guard scratch(top, DIR) else { ui::error(str(d, " is in the way: a /try that was cut off left it, or it came with the project. Remove it (and run `git worktree prune` if it held worktrees), then /try again")); return; }
    var g:       u8[>..]     = []; goal(history, g);
    var exe:     u8[>..]     = []; sys::self_exe(exe);
    var handles: i32[>..]    = [];
    var gds:     GitDir[>..] = []; // git dir of each worktree, read before anything runs in it
    var i = 0;
    for a in aps {
        i++;
        var o: u8[>..] = [];
        if git(top, str("worktree add -q -b jgoose-try/", i, " ", DIR, "/", i, " ", base), o) != 0 {
            gitinfo::why(top, o);
            ui::error(str("git worktree add failed: ", trim(o))); handles.push(-1); gds.push(GitDir { p: [] }); continue;
        }
        o.clear(); git(str(d, "/", i), "rev-parse --absolute-git-dir", o);
        let gp = trim(o); gds.push(GitDir { p: if gp.len <= 1024 { gp } else { "" } });
        var p: u8[>..] = [];
        p.append(str("Implement this approach: ", a));
        let typed = p.len;   // the approach is what the user typed: its @files are attached. Not the goal, a message as it was sent
        if g.len > 0 { p.append(str("\n\nGoal: ", g)); }
        p.append("\n\nWork only in the current directory. If the project has tests, run them and report the result in one line starting with \"Tests:\".");
        put(d, str(i, ".prompt"), p);
        put(d, str(i, ".prompt.approach"), a);
        var cmd: u8[>..] = [];
        cmd.append("exec "); sq(exe, cmd); cmd.append(str(" -p - --stdin-typed ", typed, " --json --yes --model ")); sq(cfg.model, cmd);
        // Nobody is asked before a child's commands run, so they are sandboxed unless the user chose otherwise.
        if sandbox::mode == sandbox::OFF && !sandbox::chosen { cmd.append(" --sandbox"); }
        cmd.append(str(" < ../", i, ".prompt > ../", i, ".json 2> ../", i, ".err"));
        handles.push(sys::proc_open_keys(cmd, str(d, "/", i), 1));
    }
    put(d, "state", str("base ", base, "\nn ", aps.len, "\n"));
    ui::info(str("running ", aps.len, " approaches in parallel under ", DIR, "/ (Esc cancels)..."));
    var running = 0; for h in handles { if h >= 0 { running++; } }
    var cancelled = false;
    var buf: u8[>..] = [];
    while running > 0 {
        if !cancelled && ui::poll_cancel() { cancelled = true; for h in handles { if h >= 0 { sys::proc_kill(h); } } }
        running = 0;
        for k in 0..handles.len {
            let h = handles[k];
            guard h >= 0;
            buf.clear();
            if sys::proc_read(h, 20, buf) == 1 { running++; } else { sys::proc_close(h); handles[k] = -1; }
        }
    }
    // commit each approach on its branch so /compare and keep work on plain git refs
    gitinfo::forget();   // the runs may have changed the config
    let old = sandbox::mode; var sw: u8[>..] = [];
    sandbox::apply(cfg, sandbox::OFF, sw);
    var k = 0;
    for &gd in gds {
        k++;
        guard gd.p.len > 0;
        var o: u8[>..] = []; let wt = str(d, "/", k);
        var r = Result { .. }; read_result(str(wt, ".json"), r);
        var fl: u8[>..] = []; if !inj::off && (!r.ok || r.untrusted || inj::active()) { own_filter(gd.p, wt, fl); }
        if fl.len > 0 {
            put(d, str(k, ".refused"), "");
            ui::error(str("approach ", k, " was not committed or checked: it may have read untrusted content, and git would run a program of this repository on its files (", fl, "). They are in ", DIR, "/", k, " until /compare drop"));
            gd.p.clear(); continue;
        }
        var saved = add_all(gd.p, wt, o) == 0;
        if saved && git_in(gd.p, wt, str(gitinfo::DIFF, "--cached --quiet"), o) != 0 { saved = git_in(gd.p, wt, str(AS_JGOOSE, "commit -q --no-verify -m 'jgoose try ", k, "'"), o) == 0; }
        if !saved {
            put(d, str(k, ".refused"), "");
            gitinfo::why(top, o);
            ui::error(str("approach ", k, " could not be committed, its files are in ", DIR, "/", k, " until /compare drop:\n", trim(o)));
            gd.p.clear();
        }
    }
    sandbox::apply(cfg, old, sw);
    st.base.clear(); st.base.append(base); st.n = aps.len;
    if check.len > 0 && !cancelled { cancelled = !run_checks(cfg, d, gds, check); }
    var out: u8[>..] = [];
    if cancelled { out.append("cancelled\n"); }
    summary(top, st, out);
    ui::info(out);
}

fn cleanup(top: const u8[:], n: i64) {
    for i in 1..n + 1 {
        var o: u8[>..] = [];
        git(top, str("worktree remove --force ", DIR, "/", i), o);
        git(top, str("branch -D jgoose-try/", i), o);
    }
    var o: u8[>..] = [];
    sys::run(str("rm -rf ", DIR), top, 60000, o);
    git(top, "worktree prune", o);
}

fn run_compare(cfg: const jc::Config&, arg: const u8[:]) {
    var top: u8[>..] = [];
    guard toplevel(cfg.cwd, top) else { ui::error("/compare needs a git repository"); return; }
    var st = State { base: [], n: 0 };
    guard read_state(top, st) else { ui::error("no pending /try"); return; }
    let a = trim(arg);
    if a.len == 0 { var out: u8[>..] = []; summary(top, st, out); ui::info(out); return; }
    if a == "drop" { cleanup(top, st.n); ui::info(str("dropped ", st.n, " approaches")); return; }
    let w, rest, _s = split_once(a, ' ');
    let keep = w == "keep";
    let ns = if keep { trim(rest) } else { a };
    var n, ok = parse_int(ns);
    var id: u8[>..] = [];   // the commit that was checked: the branch could move before the merge
    if keep && ns == "best" {
        n = best(top, st); ok = n > 0;
        guard ok else { ui::error("no approach passed a check (/try --check \"command\" a | b)"); return; }
        guard still_checked(top, n, id) else { ui::error(str("approach ", n, " changed after it passed the check. Look at it with /compare ", n, ", then /compare keep ", n)); return; }
    }
    guard ok && n >= 1 && n <= st.n else { ui::error(str("usage: /compare [n] | keep <n> | drop   (n in 1..", st.n, ")")); return; }
    if refused(top, n) { ui::error(str("approach ", n, " was not committed. Its files are in ", DIR, "/", n, ": copy what you want from there, then /compare drop")); return; }
    if keep && ::file_exists(str(top, "/", DIR, "/", n, ".unsaved")) { ui::error(str("the check changed files of approach ", n, " and they could not be committed. They are in ", DIR, "/", n, ": copy what you want from there, then /compare drop")); return; }
    if !keep {
        var o: u8[>..] = [];
        git(top, str(gitinfo::DIFF, st.base, " jgoose-try/", n), o);
        if o.len == 0 { ui::info(str("approach ", n, ": no changes")); return; }
        if o.len > 60000 { o.resize(60000); o.append("\n... (diff truncated)"); }
        ui::info(o); return;
    }
    var why: u8[>..] = [];
    guard !dirty(top, why) else { ui::error(str("refusing to merge: the worktree has uncommitted changes:\n", why)); return; }
    var o: u8[>..] = [];
    if id.len == 0 { id.append(str("jgoose-try/", n)); }
    var mods: u8[>..] = []; gitinfo::modules(top, id, mods);
    if git(top, str(mods, "merge --no-edit --no-verify -m 'Merge approach ", n, " of jgoose try' ", id), o) != 0 {
        var x: u8[>..] = []; git(top, "merge --abort", x);
        gitinfo::why(top, o);
        ui::error(str("merge failed (aborted, nothing changed, try worktrees kept):\n", trim(o))); return;
    }
    cleanup(top, st.n);
    ui::info(str("kept approach ", n, ":\n", trim(o), "\nremoved all try worktrees and branches"));
}
