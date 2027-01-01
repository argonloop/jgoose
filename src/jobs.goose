// Background runs: `jgoose bg -p TASK [options]` and `jgoose jobs ...`.
// <home>/jobs/<id>/: prompt, args (shell-quoted options), cwd, pid, lock, log, result.json, state (done|failed|stopped).
// A small runner process (`jgoose __job <id>`) starts the headless run and starts it again if it crashes; the run saves
// its session before every model request, so it continues where it was. The runner and the run hold a lock on `lock`,
// which is how a live job is told apart from one that a crash or a restart of the machine interrupted.
namespace jobs;
import std;
import os;
import src.types;
import src.sys;
import src.session;
import src.meta;
import src.undo;
import src.mcp_rpc;
import src.ui;
import src.branch_try;

let MAX_CRASHES: i64 = 3;

fn dir_of(cfg: const jc::Config&, id: const u8[:]) -> u8[>..] { return str(cfg.home, "/jobs/", id); }
fn get(path: const u8[:], out: u8[>..]&) -> bool { var t: u8[>..] = []; guard ::read_file(path, t) else { return false; } out.append(trim(t)); return true; }

// "running" | "interrupted" | "done" | "failed" | "stopped"
fn state_of(cfg: const jc::Config&, id: const u8[:], out: u8[>..]&) {
    let d = dir_of(cfg, id);
    if get(str(d, "/state"), out) && out.len > 0 { return; }
    let fd = sys::lock_file(str(d, "/lock"));
    if fd < 0 { out.append("running"); return; }
    sys::fd_close(fd);
    out.clear();
    if get(str(d, "/state"), out) && out.len > 0 { return; }   // it ended between the two looks
    var r = brtry::Result { .. };
    brtry::read_result(str(d, "/result.json"), r);
    out.append(if !r.ok { "interrupted" } else if r.is_error { "failed" } else { "done" });
}

fn locked(d: const u8[:]) -> bool {
    let fd = sys::lock_file(str(d, "/lock"));
    if fd >= 0 { sys::fd_close(fd); }
    return fd < 0;
}

fn launch(cfg: const jc::Config&, id: const u8[:]) -> bool {
    let d = dir_of(cfg, id);
    var cwd: u8[>..] = [];
    guard get(str(d, "/cwd"), cwd) && ::is_dir(cwd) else { return false; }
    var exe: u8[>..] = []; sys::self_exe(exe);
    var cmd: u8[>..] = []; cmd.append("exec "); mcprpc::shell_quote(cmd, exe); cmd.append(" __job "); mcprpc::shell_quote(cmd, id);
    ::delete_file(str(d, "/state"));
    let pid = sys::spawn_detached(cmd, cwd, str(d, "/log"));
    guard pid > 0 else { return false; }
    return true;
}

// `jgoose __job <id>`: the runner.
fn runner(cfg: const jc::Config&, id: const u8[:]) -> i32 {
    let d = dir_of(cfg, id);
    let fd = sys::lock_file(str(d, "/lock"));
    guard fd >= 0 else { ::write_stderr("this job is already running\n"); return 1; }
    ::write_file_atomic(str(d, "/pid"), str(sys::getpid(), "\n"));   // only the runner that got the lock, so stop finds the right one
    sys::setenv("JGOOSE_HOME", cfg.home);
    sys::setenv("JGOOSE_LOCK_FD", str(fd));
    var exe:     u8[>..] = []; sys::self_exe(exe);
    var args:    u8[>..] = []; get(str(d, "/args"), args);
    var crashes: i64     = 0;
    loop {
        let saved = session::exists(cfg, id);
        var cmd: u8[>..] = []; cmd.append("exec "); mcprpc::shell_quote(cmd, exe);
        if saved { cmd.append(" --json --continue --resume "); mcprpc::shell_quote(cmd, id); }
        else { cmd.append(" -p - --json --session "); mcprpc::shell_quote(cmd, id); }
        cmd.append(str(" ", args, " < "));
        if saved { cmd.append("/dev/null"); } else { mcprpc::shell_quote(cmd, str(d, "/prompt")); }
        cmd.append(" > "); mcprpc::shell_quote(cmd, str(d, "/result.json"));
        let code = sys::system_keys(cmd);   // another jgoose
        var r = brtry::Result { .. };
        brtry::read_result(str(d, "/result.json"), r);
        if r.ok { ::write_file_atomic(str(d, "/state"), if r.is_error { "failed\n" } else { "done\n" }); return 0; }
        if code == 1 || code == 2 { ::write_file_atomic(str(d, "/state"), "failed\n"); return 1; }   // refused to start: see the log
        crashes++;
        ::write_stderr(str("jgoose job: the run ended unexpectedly (exit ", code, "), crash ", crashes, " of ", MAX_CRASHES, "\n"));
        if crashes >= MAX_CRASHES { ::write_file_atomic(str(d, "/state"), "failed\n"); return 1; }
        ::sleep_ms(1000 * crashes);
    }
}

fn start(cfg: const jc::Config&, argv: const u8[:][:], out: u8[>..]&) -> bool {
    var task: u8[>..] = []; var args: u8[>..] = []; var free = false;
    var typed = true;   // a task read from a pipe (-p -) is not what the user typed: its @paths attach nothing
    var i = 0;
    while i < argv.len {
        let a = argv[i];
        if a == "-p" {
            guard i + 1 < argv.len else { out.append("missing value for -p\n"); return false; }
            if argv[i + 1] == "-" { ::read_stdin(task); typed = false; } else { task.append(argv[i + 1]); }
            i += 2; continue;
        }
        for bad in ["--json", "--resume", "--session", "--continue", "--plain", "--print"] { if a == bad { out.append(str(a, " cannot be used with bg\n")); return false; } }
        if a == "--yes" || a == "-y" || a == "--allow" { free = true; }
        args.push(' '); mcprpc::shell_quote(args, a); i++;
    }
    guard trim(task).len > 0 else { out.append("usage: jgoose bg -p TASK [--yes] [--until CMD] [--budget USD] [--model M] ...\n"); return false; }
    if typed { args.append(str(" --stdin-typed ", task.len)); }   // for the runner's jgoose, which gets the task on stdin
    var id: u8[>..] = []; session::new_id(id);
    let d = dir_of(cfg, id);
    ::make_dir(cfg.home); ::make_dir(str(cfg.home, "/jobs")); ::make_dir(d);
    ::write_file(str(d, "/prompt"), task); ::write_file(str(d, "/args"), args); ::write_file(str(d, "/cwd"), cfg.cwd);
    guard launch(cfg, id) else { out.append("cannot start the background process\n"); return false; }
    out.append(str("started ", id, "\n  jgoose jobs            all runs\n  jgoose jobs log ", id, "\n  jgoose jobs stop ", id, "\n"));
    if !free { out.append("note: nobody can answer questions in the background; without --yes or --allow, commands and edits are refused\n"); }
    return true;
}

// Newest first.
fn each_job<F>(cfg: const jc::Config&) {
    var names: u8[>..] = [];
    guard ::list_dir(str(cfg.home, "/jobs"), names) else { return; }
    let parts = split(names, '\n');
    var i = parts.len - 1;
    while i >= 0 { if session::valid_id(parts[i]) { F(parts[i]); } i--; }
}

fn interrupted(cfg: const jc::Config&) -> i64 {
    var n: i64 = 0;
    each_job(cfg) { id => var s: u8[>..] = []; state_of(cfg, id, s); if s == "interrupted" { n++; } };
    return n;
}
fn notice(cfg: const jc::Config&, out: u8[>..]&) {
    let n = interrupted(cfg);
    if n > 0 { out.append(str(n, " background run", if n == 1 { " was" } else { "s were" }, " interrupted. /jobs resume continues ", if n == 1 { "it." } else { "them." })); }
}

fn cmd(cfg: const jc::Config&, argv: const u8[:][:], out: u8[>..]&) -> bool {
    if argv.len == 0 || argv[0] == "list" {
        var n = 0;
        each_job(cfg) { id =>
            n++;
            var s: u8[>..] = []; state_of(cfg, id, s);
            var p: u8[>..] = []; get(str(dir_of(cfg, id), "/prompt"), p);
            var m = meta::M {}; meta::load(cfg, id, m);
            out.append(str(id, "  ", s)); for _k in s.len..12 { out.push(' '); }
            out.append("$"); format_flt(out, m.cost, 4); out.append("  "); ui::oneline(out, p, 60); out.push('\n');
        };
        if n == 0 { out.append("no background runs (start one with: jgoose bg -p TASK --yes)\n"); }
        return true;
    }
    let what = argv[0];
    if what == "resume" && argv.len == 1 {
        var n = 0; var bad = 0;
        each_job(cfg) { id => var s: u8[>..] = []; state_of(cfg, id, s); if s == "interrupted" { if launch(cfg, id) { n++; out.append(str("resumed ", id, "\n")); } else { bad++; out.append(str("cannot resume ", id, " (is its directory gone?)\n")); } } };
        if n == 0 && bad == 0 { out.append("nothing to resume\n"); }
        return bad == 0;
    }
    guard argv.len == 2 && (what == "show" || what == "log" || what == "stop" || what == "resume" || what == "remove") else {
        out.append("usage: jobs [list] | jobs show|log|stop|resume|remove ID | jobs resume\n"); return false;
    }
    let id = argv[1]; let d = dir_of(cfg, id);
    guard session::valid_id(id) && ::is_dir(d) else { out.append(str("no such job: ", id, "\n")); return false; }
    var s: u8[>..] = []; state_of(cfg, id, s);
    if what == "log" {
        var t: u8[>..] = []; ::read_file(str(d, "/log"), t);
        let from = max(0, t.len - 20000);
        out.append(t[from..]); if t.len == 0 { out.append("(nothing logged yet)\n"); }
        return true;
    }
    if what == "show" {
        var m = meta::M {}; meta::load(cfg, id, m);
        var r = brtry::Result { .. }; brtry::read_result(str(d, "/result.json"), r);
        var p: u8[>..] = []; get(str(d, "/prompt"), p);
        out.append(str("job ", id, ": ", s, "\ntask: ", p, "\ncost: $")); format_flt(out, m.cost, 4);
        if r.ok { out.append(str("\n\n", trim(r.text))); }
        out.append("\n"); return true;
    }
    if what == "stop" {
        guard s == "running" else { out.append(str(id, " is not running (", s, ")\n")); return false; }
        var pt: u8[>..] = []; get(str(d, "/pid"), pt);
        let pid, ok = parse_int(pt);
        guard ok && pid > 1 else { out.append("no process id recorded\n"); return false; }
        ::write_file_atomic(str(d, "/state"), "stopped\n");
        sys::kill_group(pid as i32);
        for _i in 0..100 { if !locked(d) { break; } ::sleep_ms(50); }   // stopped means it has let go, so resume can start at once
        if locked(d) { ::delete_file(str(d, "/state")); out.append(str(id, " did not stop within 5 seconds and is still running\n")); return false; }
        out.append(str("stopped ", id, "\n")); return true;
    }
    if what == "remove" {
        guard s != "running" && !locked(d) else { out.append("stop it first\n"); return false; }
        undo::remove_dir(d); out.append(str("removed ", id, " (its session is kept)\n")); return true;
    }
    guard s == "interrupted" || s == "stopped" else { out.append(str(id, " is ", s, ", nothing to resume\n")); return false; }
    guard launch(cfg, id) else { out.append(str("cannot resume: its directory is gone or ", dir_of(cfg, id), "/log cannot be written\n")); return false; }
    out.append(str("resumed ", id, "\n")); return true;
}
