// Project instructions / memory files for the system prompt. OWNER: coordinator (agent lane).
namespace amem;
import std;
import os;
import src.types;
import src.sys;
import src.gitinfo;
import src.ui;
import src.tools_path;

let FILE_MAX:  i64 = 20000;    // per-file cap
let TOTAL_MAX: i64 = 60000;    // all instruction files together
let NAMES = ["AGENTS.md", "CLAUDE.md", "JGOOSE.md"];

var skipped: u8[>..] = [];   // project files left out so far, each as "\npath\n"
var pending: u8[>..] = [];   // notices about them not shown yet

// Physical form of an absolute path (symlinks resolved). False if it does not resolve.
fn real(p: const u8[:], out: u8[>..]&) -> bool {
    var n: u8[>..] = []; tpath::norm(p, n);
    return tpath::canon(n, out);
}

// Where project file p really is: its symlinks are resolved once, and rel gets the part below real_dir (from real()).
// False if that is not below real_dir. A clone can ship a project file as a link to any file of this machine, and
// reading it here would skip the question the read tool asks outside the project.
fn below(real_dir: const u8[:], p: const u8[:], rel: u8[>..]&) -> bool {
    var rp: u8[>..] = [];
    guard real_dir.len > 0 && real(p, rp) && tpath::under(rp, real_dir) && rp.len > real_dir.len else { return false; }
    rel.append(rp[if real_dir == "/" { 1 } else { real_dir.len + 1 }..]);
    return true;
}

// Reads the file below() found, by walking rel down from real_dir without following a link: what was checked is what
// is read. Reading p by name again could follow a link put there after the check. Returns a tpath::AT_* result;
// AT_LINK (a link is there now) is noted with skip(p).
fn read_below(real_dir: const u8[:], rel: const u8[:], p: const u8[:], out: u8[>..]&) -> i32 {
    let r = sys::at_read(real_dir, rel, out);
    if r == tpath::AT_LINK { skip(p); }
    return r;
}

// Reads project file p if it really is below real_dir. Returns tpath::AT_OK, or AT_LINK when it leaves real_dir
// (noted with skip(p)), or another at_read result when it cannot be read.
fn read_in(real_dir: const u8[:], p: const u8[:], out: u8[>..]&) -> i32 {
    var rel: u8[>..] = [];
    guard below(real_dir, p, rel) else { skip(p); return tpath::AT_LINK; }
    return read_below(real_dir, rel, p, out);
}

// Notes that project file p was left out. report() tells the user, once per file.
fn skip(p: const u8[:]) {
    let key = str("\n", p, "\n");
    guard find(skipped, key) < 0;
    skipped.append(key);
    pending.append(str("skipped ", p, ": symlink to a file outside the project\n"));
}

// Shows the notices collected by skip(). Called where the UI can show them, not from listings made before it is up.
fn report() {
    guard pending.len > 0;
    ui::info(trim_end(pending));
    pending.clear();
}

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

// F(real_dir, path) for each project instruction file that exists: cwd files, then git-root files (if different).
// real_dir is the physical directory the file must stay in.
fn each_project_file<F>(cfg: const jc::Config&) {
    var dirs: u8[>..] = []; dirs.append(cfg.cwd); dirs.push('\n');
    var root: u8[>..] = []; gitinfo::toplevel(cfg.cwd, root);
    if root.len > 0 && root != cfg.cwd {
        dirs.append(root); dirs.push('\n');
    }
    each_split(dirs, '\n') { d =>
        if d.len > 0 {
            var rd: u8[>..] = []; real(d, rd);
            for n in NAMES {
                var p: u8[>..] = []; p.append(d); if d[d.len - 1] != '/' { p.push('/'); } p.append(n);
                if ::file_exists(p) { F(rd, p); }
            }
        }
    };
}

// Appends the existing instruction file paths, one per line: cwd files, git-root files (if different), global memory.
// A project file must really be in its directory; the global memory is the user's own file and may be a link.
fn paths(cfg: const jc::Config&, out: u8[>..]&) {
    each_project_file(cfg) { rd, p =>
        var rel: u8[>..] = [];
        if below(rd, p, rel) { out.append(p); out.push('\n'); } else { skip(p); }
    };
    var g: u8[>..] = []; global_path(cfg, g);
    if ::file_exists(g) { out.append(g); out.push('\n'); }
}

// Appends one instruction file under its header, within the caps. start: where the instructions begin in out.
fn add(out: u8[>..]&, start: i64, p: const u8[:], data: const u8[:]) {
    guard out.len - start < TOTAL_MAX;
    out.append("\n\n# Instructions from "); out.append(p); out.append("\n\n");
    var room = TOTAL_MAX - (out.len - start);
    if room > FILE_MAX { room = FILE_MAX; }
    if data.len > room { out.append(data[..room]); out.append("\n... (truncated)"); }
    else { out.append(trim_end(data)); }
}

// Appends every instruction file under a "# Instructions from <path>" header, capped in size. Each project file is
// resolved and read in one step (read_in), not listed first and opened by name later.
fn load(cfg: const jc::Config&, out: u8[>..]&) {
    let start = out.len;
    each_project_file(cfg) { rd, p =>
        var data: u8[>..] = [];
        if read_in(rd, p, data) == tpath::AT_OK { add(out, start, p, data); }
    };
    var g:    u8[>..] = []; global_path(cfg, g);
    var data: u8[>..] = [];
    if ::read_file(g, data) { add(out, start, g, data); }
    report();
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
