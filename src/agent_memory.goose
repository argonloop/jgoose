// Project instructions / memory files for the system prompt. OWNER: coordinator (agent lane).
namespace amem;
import std;
import os;
import src.types;
import src.sys;
import src.gitinfo;

let FILE_MAX:  i64 = 20000;    // per-file cap
let TOTAL_MAX: i64 = 60000;    // all instruction files together
let NAMES = ["AGENTS.md", "CLAUDE.md", "JGOOSE.md"];

fn run_trim(cmd: const u8[:], cwd: const u8[:], out: u8[>..]&) -> bool {
    var o: u8[>..] = [];
    let code = sys::run(cmd, cwd, 5000, o);
    guard code == 0 else { return false; }
    out.append(trim(o));
    return true;
}

fn global_path(cfg: const jc::Config&, out: u8[>..]&) {
    if cfg.home.len > 0 { out.append(cfg.home); }
    else { var h: u8[>..] = []; ::env("HOME", h); out.append(h); out.append("/.jgoose"); }
    out.append("/JGOOSE.md");
}

// Appends the existing instruction file paths, one per line: cwd files, git-root files (if different), global memory.
fn paths(cfg: const jc::Config&, out: u8[>..]&) {
    var dirs: u8[>..] = []; dirs.append(cfg.cwd); dirs.push('\n');
    var root: u8[>..] = []; gitinfo::toplevel(cfg.cwd, root);
    if root.len > 0 && root != cfg.cwd {
        dirs.append(root); dirs.push('\n');
    }
    each_split(dirs, '\n') { d =>
        if d.len > 0 { for n in NAMES {
            var p: u8[>..] = []; p.append(d); if d[d.len - 1] != '/' { p.push('/'); } p.append(n);
            if ::file_exists(p) { out.append(p); out.push('\n'); }
        } }
    };
    var g: u8[>..] = []; global_path(cfg, g);
    if ::file_exists(g) { out.append(g); out.push('\n'); }
}

// Appends every instruction file under a "# Instructions from <path>" header, capped in size.
fn load(cfg: const jc::Config&, out: u8[>..]&) {
    var ps: u8[>..] = []; paths(cfg, ps);
    let start = out.len;
    each_split(ps, '\n') { p =>
        var data: u8[>..] = [];
        if p.len > 0 && ::read_file(p, data) && out.len - start < TOTAL_MAX {
            out.append("\n\n# Instructions from "); out.append(p); out.append("\n\n");
            var room = TOTAL_MAX - (out.len - start);
            if room > FILE_MAX { room = FILE_MAX; }
            if data.len > room { out.append(data[..room]); out.append("\n... (truncated)"); }
            else { out.append(trim_end(data)); }
        }
    };
}

// Date, OS, git branch, for the system prompt. No time of day: the prompt is the start of every request, and a clock in it
// would invalidate the provider's prompt cache each minute. The model can run `date`.
fn env_info(cfg: const jc::Config&, out: u8[>..]&) {
    var d:   u8[>..] = []; sys::local_date(d);
    var os_: u8[>..] = []; sys::uname_sm(os_);
    var br:  u8[>..] = []; gitinfo::branch_of(cfg.cwd, br);
    out.append("\n\n# Environment\nDate: "); out.append(if d.len > 10 { d[..10] } else { d[..] });
    out.append("\nOS: "); out.append(os_);
    out.append("\nWorking directory: "); out.append(cfg.cwd);
    if br.len > 0 {
        out.append("\nGit branch: "); out.append(br);
    } else { out.append("\nGit: not a repository"); }
}
