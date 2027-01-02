// `jgoose fleet --hosts A,B ...`: shares a job between machines reachable over ssh. The current commit is pushed to each
// host, every task runs there headless on its own branch, and the result comes back as a local branch
// jgoose-fleet/<run>/<n>. Nothing is merged for you.
namespace fleet;
import std;
import os;
import json;
import src.types;
import src.sys;
import src.session;
import src.mcp_rpc;
import src.ui;
import src.branch_try;
import src.gitinfo;
import src.inj;
import src.cli_cmds;

let MAX_TASKS: i64 = 32;
// git reaches a host as host:path, which is ssh, and ssh is the one named here. The repository's own config could turn
// that address into another one (url.<base>.insteadOf): fleet does not run then (gitinfo::rewrites), and gitinfo::cmd
// has the "ext::<command>" transport off. The push and the fetch say --no-recurse-submodules: with
// push.recurseSubmodules or fetch.recurseSubmodules git would push and fetch inside every submodule, with the remotes
// and programs of that repository's own config.
let SSH = "GIT_SSH_COMMAND='ssh -o BatchMode=yes' ";
let REWRITES = "this repository's own git config rewrites addresses (url.<base>.insteadOf or pushInsteadOf), so what goes to a host you name could go to another one. If those lines are yours, move them to your global git config";
// git in the script a host runs, in the repository that was made there a moment ago: its config is the one of the
// host's user, and a task could have changed it. No hooks, no fsmonitor, no fetch of a missing object, and no server
// for git-lfs (as gitinfo::SAFE): the project's .lfsconfig would name it, and the push took no git-lfs file along anyway.
let RGIT = "GIT_NO_LAZY_FETCH=1 GIT_LFS_SKIP_DOWNLOAD_ERRORS=1 git -c core.fsmonitor=false -c core.hooksPath=/dev/null -c lfs.url= ";
struct Task { text: u8[..32768], host: i64, h: i32, state: i32, t0: f64, secs: f64, cost: f64, ok: bool, note: u8[..400] }
struct Host { name: u8[..256], busy: bool, up: bool, keep: bool, dir: u8[..96] }

// Splits a job with a local read-only run. Expects a JSON array of strings in the answer.
fn parse_tasks(text: const u8[:], tasks: Task[>..<]&) -> bool {
    let a = find(text, "["); let b = rfind(text, "]");
    guard a >= 0 && b > a else { return false; }
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(text[a..b + 1], doc, dec);
    guard root else { return false; }
    var ok = true;
    json::each(root) { t => let s, is = json::as_string(t); if is && trim(s).len > 0 { if !add(tasks, s) { ok = false; } } else { ok = false; } };
    return ok && tasks.len > 0;
}
fn add(tasks: Task[>..<]&, s: const u8[:]) -> bool {
    guard s.len <= 32000 && tasks.len < MAX_TASKS else { return false; }
    tasks.push(Task { text: s, host: -1, h: -1, state: 0, t0: 0.0, secs: 0.0, cost: 0.0, ok: false, note: [] });
    return true;
}

fn cmd(cfg: const jc::Config&, argv: const u8[:][:], out: u8[>..]&) -> bool {
    var hosts: Host[>..] = []; var tasks: Task[>..<] = []; var job: u8[>..] = []; var want: i64 = 0; var fwd = false; var extra: u8[>..] = []; var plan_opts: u8[>..] = [];
    var i = 0;
    while i < argv.len {
        let a = argv[i];
        if a == "--forward-keys" { fwd = true; i++; continue; }
        if a == "--yes" || a == "-y" { i++; continue; }   // always on: nobody is there to ask
        if a == "--no-guard" { inj::off = true; i++; continue; }
        if a == "--no-sandbox" || a == "--sandbox" { extra.append(str(" ", a)); i++; continue; }
        guard i + 1 < argv.len else { out.append(str("missing value for ", a, "\n")); return false; }
        let v = argv[i + 1]; i += 2;
        if a == "--hosts" {
            for h in split(v, ',') {
                let t = trim(h); guard t.len > 0;
                guard t.len <= 256 && t[0] != '-' else { out.append(str("bad host: ", t, "\n")); return false; }
                hosts.push(Host { name: t, busy: false, up: false, keep: false, dir: [] });
            }
        }
        else if a == "--task" { guard add(tasks, v) else { out.append(str("at most ", MAX_TASKS, " tasks of 32 KB\n")); return false; } }
        else if a == "--split" { let n, ok = parse_int(v); guard ok && n >= 2 && n <= MAX_TASKS else { out.append("--split needs 2 to 32\n"); return false; } want = n; }
        else if a == "-p" { job.append(v); }
        else if a == "--model" || a == "--provider" || a == "--budget" || a == "--until" || a == "--until-max" || a == "--allow" {
            extra.append(str(" ", a, " ")); mcprpc::shell_quote(extra, v);
            if a == "--model" || a == "--provider" || a == "--budget" { plan_opts.append(str(" ", a, " ")); mcprpc::shell_quote(plan_opts, v); }
        }
        else { out.append(str("fleet: unknown option: ", a, "\n")); return false; }
    }
    guard hosts.len >= 1 && hosts.len <= 16 && ((tasks.len > 0) != (want > 0 && job.len > 0)) else {
        out.append("usage: jgoose fleet --hosts A,B (--task T [--task T2 ...] | --split N -p JOB) [--forward-keys] [--until CMD] [--model M] [--budget USD]\n"); return false;
    }
    var top: u8[>..] = [];
    guard brtry::toplevel(cfg.cwd, top) else { out.append("fleet needs a git repository\n"); return false; }
    var why: u8[>..] = [];
    guard !brtry::dirty(top, why) else { out.append(str("fleet sends the current commit, so commit or stash first:\n", why, "\n")); return false; }
    var head: u8[>..] = [];
    guard brtry::git(top, "rev-parse --verify HEAD", head) == 0 else { out.append("fleet needs at least one commit\n"); return false; }
    let base = trim(head);
    guard !gitinfo::rewrites(top) else { out.append(str("fleet does not run here: ", REWRITES, ".\n")); return false; }
    var run: u8[>..] = []; session::new_id(run);
    var e:   u8[>..] = []; var wary = ::env("JGOOSE_UNTRUSTED", e) && e.len > 0; // started by a session that read untrusted content
    if inj::off { extra.append(" --no-guard"); }
    var planned = 0.0;   // what the planner cost
    if want > 0 {
        ::write_stderr("planning the split...\n");
        var exe: u8[>..] = []; sys::self_exe(exe);
        var c:   u8[>..] = []; c.append("exec "); mcprpc::shell_quote(c, exe); c.append(" --json --mode plan"); c.append(plan_opts); c.append(" -p ");
        mcprpc::shell_quote(c, str("Split the job below into at most ", want, " independent tasks for agents that work at the same time in separate copies of this repository. Tasks must not edit the same files and must not depend on each other. Each task text must be complete on its own. Use fewer tasks if the job does not split well. Look at the repository first. Answer with only a JSON array of strings.\n\nJob: ", job));
        c.append(" </dev/null 2>/dev/null");
        var t: u8[>..] = [];
        let h = sys::proc_open_keys(c, top, 0);
        guard h >= 0 else { out.append("cannot start the planner\n"); return false; }
        while sys::proc_read(h, 200, t) == 1 {}
        sys::proc_close(h);
        let tmp = str(cfg.home, "/fleet-", run, "-plan.json"); ::write_file(tmp, t);
        var r = brtry::Result { .. }; brtry::read_result(tmp, r); ::delete_file(tmp);
        planned = r.cost;
        guard r.ok && !r.is_error && parse_tasks(r.text, tasks) && tasks.len <= want else { out.append(str("could not split the job; give the tasks yourself with --task\n", r.text, "\n")); return false; }
        wary = wary || r.untrusted;   // the tasks may carry what the planner read
    }
    // set up every host. Asked again: the planner ran since
    guard !gitinfo::rewrites(top) else { out.append(str("fleet does not run here: ", REWRITES, ".\n")); return false; }
    var up = 0; var hn = 0;
    for &h in hosts {
        hn++;
        h.dir.append(str(".jgoose-fleet/", run, "-", hn));   // in the remote home, not under ~/.jgoose, which the sandbox protects. One for each entry: a host can be named twice
        ::write_stderr(str("preparing ", h.name, "\n"));
        guard clicmd::ensure_remote(h.name);
        var qh: u8[>..] = []; mcprpc::shell_quote(qh, h.name);
        var o:  u8[>..] = [];
        // another platform keeps the jgoose it has: it must know the injection guard, because tasks run with --yes,
        // and JGOOSE_KEY_FD, because that is how forwarded keys reach it
        let known = sys::run(str("ssh -o BatchMode=yes ", qh, " '$HOME/.jgoose/bin/jgoose --help 2>&1 | grep -q -e --no-guard || exit 2", if fwd { "; LC_ALL=C grep -q JGOOSE_KEY_FD \"$HOME/.jgoose/bin/jgoose\" || exit 3" } else { "" }, "'"), top, 60000, o);
        if known != 0 {
            ::write_stderr(str(h.name, ": its ~/.jgoose/bin/jgoose is too old (", if known == 3 { "it cannot take forwarded keys" } else { "no injection guard" }, "); update it there\n")); continue;
        }
        o.clear();
        if sys::run(str("ssh -o BatchMode=yes ", qh, " 'mkdir -p ", h.dir, " && ", RGIT, "init -q ", h.dir, "/repo'"), top, 60000, o) != 0 { ::write_stderr(str(h.name, ": ", trim(o), "\n")); continue; }
        var url: u8[>..] = []; mcprpc::shell_quote(url, str(h.name, ":", h.dir, "/repo"));
        o.clear();
        if sys::run(str(SSH, gitinfo::cmd(top), "push -q --no-verify --no-recurse-submodules ", url, " ", base, ":refs/heads/jgoose-base"), top, 600000, o) != 0 { ::write_stderr(str(h.name, ": ", trim(o), "\n")); continue; }
        h.up = true; up++;
    }
    guard up > 0 else { out.append("no host could be used\n"); return false; }
    // --forward-keys: the settings are exported in the host's shell. The keys are not: they would be in the environment
    // jgoose starts with there, where other programs of that user could read them. jgoose gets them as the lines of a
    // here-document on a descriptor of its own (JGOOSE_KEY_FD), as the jgoose of `jgoose ssh` gets its key file.
    var keys:   u8[>..] = [];
    var secret: u8[>..] = [];
    for k in ["ANTHROPIC_API_KEY", "OPENAI_API_KEY", "OPENROUTER_API_KEY", "JGOOSE_PROVIDER", "JGOOSE_MODEL", "JGOOSE_BASE_URL"] {
        var v: u8[>..] = [];
        guard fwd && ::env(k, v) && v.len > 0;
        if !ends_with(k, "_API_KEY") { keys.append(str("export ", k, "=")); mcprpc::shell_quote(keys, v); keys.push('\n'); }
        else if find(v, "\n") >= 0 { ::write_stderr(str(k, " has a line break in it and is not forwarded\n")); }
        else { secret.append(str(k, "=", v, "\n")); }
    }
    if wary { keys.append("export JGOOSE_UNTRUSTED='the tasks of this fleet run'\n"); }
    var take: u8[>..] = [];   // ends the line that starts jgoose on the host
    if secret.len > 0 { keys.append("export JGOOSE_KEY_FD=3\n"); take.append(str(" 3<<'JGOOSE_KEYS'\n", secret, "JGOOSE_KEYS")); }
    take.append("\n)\n");
    var left = tasks.len;
    while left > 0 {
        var n = 0;
        for &t in tasks {
            n++;
            if t.state == 0 {
                var hi: i64 = -1; var k: i64 = 0;
                for h in hosts { if hi < 0 && h.up && !h.busy { hi = k; } k++; }
                guard hi >= 0;
                hosts[hi].busy = true; t.host = hi; t.state = 1; t.t0 = ::time();
                var qh: u8[>..] = []; mcprpc::shell_quote(qh, hosts[hi].name);
                // the script goes through stdin, so keys and prompts never show up in a process list
                // and only jgoose gets the keys, the host's own ones included: git below can run filter programs
                var s: u8[>..] = [];
                s.append(str("cd \"$HOME/", hosts[hi].dir, "/repo\" && env -u ANTHROPIC_API_KEY -u OPENAI_API_KEY -u OPENROUTER_API_KEY -u ANTHROPIC_AUTH_TOKEN ", RGIT, "worktree add -q -b task-", n, " ../t", n, " jgoose-base && cd ../t", n, " || exit 9\n(\n"));
                s.append(keys);
                if want > 0 {
                    // The planner wrote this task: it is not typed after -p, where its @paths would be read as files on the
                    // host. It goes to stdin, which is never scanned. --stdin-typed 0 says the same, and a jgoose on the host
                    // that is too old to leave stdin alone does not know the flag and fails instead. printf is a builtin.
                    s.append("printf '%s' "); mcprpc::shell_quote(s, t.text);
                    s.append(" | \"$HOME/.jgoose/bin/jgoose\" --json --yes"); s.append(extra); s.append(" -p - --stdin-typed 0 >../out 2>../err"); s.append(take);
                } else {   // typed after --task by the user, and sent as it is
                    s.append("exec \"$HOME/.jgoose/bin/jgoose\" --json --yes"); s.append(extra); s.append(" -p "); mcprpc::shell_quote(s, t.text); s.append(" </dev/null >../out 2>../err"); s.append(take);
                }
                s.append("rc=$?; unset ANTHROPIC_API_KEY OPENAI_API_KEY OPENROUTER_API_KEY ANTHROPIC_AUTH_TOKEN; cat ../out; [ $rc -gt 1 ] && tail -5 ../err\n");
                // the same rule as brtry::own_filter
                if !inj::off {
                    s.append("if ! grep -q '\"untrusted\":false' ../out; then\n");
                    s.append(str("  ", RGIT, "config -z --get-regexp '^(filter[.].*[.](clean|process)|lfs[.]extension[.].*)$' | tr '\\n\\000' '?\\n' > ../filters\n"));
                    s.append("  grep -vE '^filter[.][^ ?]*[.](clean|process)[?]git-lfs (clean -- %f|filter-process|filter-process --skip)$' ../filters >/dev/null && exit 7\nfi\n");
                }
                s.append(str(gitinfo::add_all(RGIT), " && ", RGIT, "-c user.name=jgoose -c user.email=jgoose@localhost -c commit.gpgsign=false commit -q --allow-empty --no-verify -m 'jgoose fleet task ", n, "' >/dev/null || exit 8\n"));
                t.h = sys::proc_open(str("ssh -o BatchMode=yes ", qh, " 'sh -s' > ", out_file(cfg, run, n, true), " 2>&1"), top, 1);
                if t.h < 0 { t.state = 2; left--; hosts[hi].busy = false; t.note.append("cannot start ssh"); continue; }
                sys::proc_write(t.h, s); sys::proc_close_stdin(t.h);
                ::write_stderr(str("task ", n, " on ", hosts[hi].name, "\n"));
            } else if t.state == 1 {
                var junk: u8[>..] = [];
                if sys::proc_read(t.h, 30, junk) != 1 {
                    let code = sys::proc_exit_code(t.h); sys::proc_close(t.h);
                    t.state = 2; left--; t.secs = ::time() - t.t0; hosts[t.host].busy = false;
                    if !finish(cfg, t, n, hosts[t.host].name, hosts[t.host].dir, run, top, base, code) { hosts[t.host].keep = true; }
                    ::write_stderr(str("task ", n, if t.ok { " done" } else { " failed" }, "\n"));
                }
            }
        }
        if left > 0 { ::sleep_ms(20); }
    }
    for h in hosts { if h.up && h.keep { out.append(str("not everything came back: the work is kept on ", h.name, " in ~/", h.dir, "\n")); } }
    for h in hosts { if h.up && !h.keep { var qh: u8[>..] = []; mcprpc::shell_quote(qh, h.name); var o: u8[>..] = []; sys::run(str("ssh -o BatchMode=yes ", qh, " 'rm -rf ", h.dir, "'"), top, 60000, o); } }
    var good = 0; var n = 0; var total = planned;
    for t in tasks {
        n++; total += t.cost; if t.ok { good++; }
        out.append(str("[", n, "] ", if t.ok { "done  " } else { "FAILED" }, "  ")); out.append(if t.host >= 0 { hosts[t.host].name[..] } else { "-" });
        out.append("  $"); format_flt(out, t.cost, 4); out.append("  "); format_flt(out, t.secs, 1); out.append("s  "); ui::oneline(out, t.text, 60);
        out.append(str("\n    ", t.note, "\n"));
    }
    out.append(str(good, " of ", tasks.len, " done, total $")); format_flt(out, total, 4);
    out.append(str("\nreview: git diff ", base[..12], " jgoose-fleet/", run, "/<n>    take one: git merge jgoose-fleet/", run, "/<n>\n"));
    return good == tasks.len;
}

fn out_file(cfg: const jc::Config&, run: const u8[:], n: i64, quoted: bool) -> u8[>..] {
    let p = str(cfg.home, "/fleet-", run, "-", n, ".json");
    var q: u8[>..] = [];
    if quoted { mcprpc::shell_quote(q, p); } else { q.append(p); }
    return q;
}
fn note(t: Task&, s: const u8[:]) { var l: u8[>..] = []; ui::oneline(l, s, 250); if l.len <= 400 { t.note.append(l); } }

// Takes in one result. False when work may exist only on the host.
fn finish(cfg: const jc::Config&, t: Task&, n: i64, host: const u8[:], rdir: const u8[:], run: const u8[:], top: const u8[:], base: const u8[:], code: i32) -> bool {
    var raw:  u8[>..] = []; let tmp = out_file(cfg, run, n, false); ::read_file(tmp, raw);
    var line: u8[>..] = [];
    each_split(raw, '\n') { let l = trim(it); if l.len > 1 && l[0] == '{' { line.clear(); line.append(l); } };
    ::write_file(tmp, line);
    var r = brtry::Result { .. }; brtry::read_result(tmp, r); ::delete_file(tmp);
    t.cost = r.cost;
    if !r.ok { note(t, str("no result (exit ", code, "): ", trim(raw))); return false; }
    if code == 7 { note(t, str("its changes were not committed on ", host, ": it read untrusted content, and git there would run a filter program on its files")); return false; }
    if code != 0 { note(t, str("its changes could not be committed on ", host, " (exit ", code, ")")); return false; }
    let br = str("jgoose-fleet/", run, "/", n);
    var url: u8[>..] = []; mcprpc::shell_quote(url, str(host, ":", rdir, "/repo"));
    var o:   u8[>..] = [];
    if gitinfo::rewrites(top) { note(t, str("its result was not fetched: ", REWRITES)); return false; }
    if sys::run(str(SSH, gitinfo::cmd(top), "fetch -q --no-tags --no-recurse-submodules ", url, " task-", n, ":refs/heads/", br), top, 600000, o) != 0 { note(t, str("cannot fetch the result: ", trim(o))); return false; }
    o.clear(); brtry::git(top, str(gitinfo::DIFF, "--shortstat ", base, " ", br), o);
    t.ok = !r.is_error;
    var why: u8[>..] = []; if r.is_error { why.append(str(" (the run reported an error: ", trim(r.text), ")")); }
    note(t, str(br, ": ", if trim(o).len > 0 { trim(o) } else { "no changes" }, why));
    return true;
}
