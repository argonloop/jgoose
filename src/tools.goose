// Tool registry and implementations. OWNER: tools lane. Keep signatures stable.
namespace tools;
import std;
import os;
import json;
import regex;
import src.types;
import src.tuned;
import src.sys;
import src.ui;
import src.diff;
import src.undo;
import src.mcp;
import src.subagent;
import src.tools_websearch;
import src.tools_path;
import src.mcp_load;

let MAX_OUT: i64 = 30000;

struct Todo { id: i64, turn: i64, status: u8[..16], content: u8[..1024] }
var todos:     Todo[>..<] = [];
var todo_next: i64        = 1;
var todo_turn: i64        = 0;   // counted up by the chat window at each turn

fn tool(out: u8[>..]&, first: bool, name: const u8[:], desc: const u8[:], schema: const u8[:]) {
    if !first { out.push(','); }
    out.append("{\"name\":"); json::format_string(out, name);
    var d: u8[>..] = []; tuned::desc(name, desc, d);
    out.append(",\"description\":"); json::format_string(out, d);
    out.append(",\"input_schema\":"); out.append(schema); out.push('}');
}

// Appends a JSON array of {"name","description","input_schema"} (Anthropic shape).
fn schema_json(out: u8[>..]&) {
    out.push('[');
    tool(out, true, "bash", "Run a shell command (sh -c) in the working directory. Returns combined stdout/stderr (truncated to ~30KB) and the exit code.",
        """{"type":"object","properties":{"command":{"type":"string","description":"Shell command to run"},"timeout_ms":{"type":"integer","description":"Timeout in milliseconds (default 120000)"}},"required":["command"]}""");
    tool(out, false, "read", "Read a text file. Returns lines prefixed with 1-based line numbers.",
        """{"type":"object","properties":{"file_path":{"type":"string","description":"Path to the file"},"start_line":{"type":"integer","description":"1-based first line (default 1)"},"limit":{"type":"integer","description":"Max lines to read (default 2000)"}},"required":["file_path"]}""");
    tool(out, false, "write", "Write a file, creating parent directories and overwriting any existing content.",
        """{"type":"object","properties":{"file_path":{"type":"string","description":"Path to the file"},"content":{"type":"string","description":"Full file content"}},"required":["file_path","content"]}""");
    tool(out, false, "edit", "Replace an exact string in a file. old_string must match exactly once unless replace_all is true.",
        """{"type":"object","properties":{"file_path":{"type":"string"},"old_string":{"type":"string","description":"Exact text to replace"},"new_string":{"type":"string","description":"Replacement text"},"replace_all":{"type":"boolean","description":"Replace every occurrence"}},"required":["file_path","old_string","new_string"]}""");
    tool(out, false, "multiedit", "Apply several exact-string edits to one file atomically (all succeed or none are written). Each edit is applied to the result of the previous one.",
        """{"type":"object","properties":{"file_path":{"type":"string"},"edits":{"type":"array","items":{"type":"object","properties":{"old_string":{"type":"string"},"new_string":{"type":"string"},"replace_all":{"type":"boolean"}},"required":["old_string","new_string"]}}},"required":["file_path","edits"]}""");
    tool(out, false, "webfetch", "Fetch a URL (HTTP GET) and return its text content with HTML tags, scripts and styles stripped (capped at 50KB).",
        """{"type":"object","properties":{"url":{"type":"string","description":"http(s) URL"}},"required":["url"]}""");
    tool(out, false, "websearch", "Search the web (DuckDuckGo). Returns numbered results with title, URL and snippet.",
        """{"type":"object","properties":{"query":{"type":"string","description":"Search query"},"max_results":{"type":"integer","description":"Max results (default 8, max 20)"}},"required":["query"]}""");
    tool(out, false, "grep", "Search file contents recursively. Returns path:line:text for matches. Skips .git, target, node_modules.",
        """{"type":"object","properties":{"query":{"type":"string","description":"Text or regex to search for"},"path":{"type":"string","description":"Directory or file (default: working directory)"},"regex":{"type":"boolean","description":"Treat query as a regex (default false)"},"glob":{"type":"string","description":"Only search files matching this glob, e.g. *.rs"}},"required":["query"]}""");
    tool(out, false, "glob", "Find files by glob pattern (supports *, ?, **). Patterns without '/' match file names.",
        """{"type":"object","properties":{"pattern":{"type":"string","description":"Glob pattern, e.g. src/**/*.goose"},"path":{"type":"string","description":"Base directory (default: working directory)"}},"required":["pattern"]}""");
    tool(out, false, "ls", "List a directory. Directories are shown with a trailing '/'.",
        """{"type":"object","properties":{"path":{"type":"string","description":"Directory (default: working directory)"}}}""");
    tool(out, false, "todo", "Manage a session todo list. action: add (content), update (id, status: pending|in_progress|completed, optional content), list.",
        """{"type":"object","properties":{"action":{"type":"string","enum":["add","update","list"]},"content":{"type":"string"},"id":{"type":"integer"},"status":{"type":"string","enum":["pending","in_progress","completed"]}},"required":["action"]}""");
    if mcpload::on() { mcpload::loader_json(out); } else { mcp::schema_json(out); }
    subagent::schema_json(out);
    mcpload::loaded_json(out);   // last, so that loading a server changes nothing before it
    out.push(']');
}

// ---- helpers ----

// The tools that change a file in the project. The permission gate, the injection guard and the UI all ask this.
fn is_edit(name: const u8[:]) -> bool { return name == "write" || name == "edit" || name == "multiedit"; }

fn resolve(cfg: const jc::Config&, p: const u8[:], out: u8[>..]&) { tpath::resolve(cfg.cwd, p, out); }

// ---- what read, grep, glob and ls may reach ----
// The permission gate looks at a call (reach) before the tool runs, and the tree can change in between: another
// process repoints a link of the project. So the tool trusts no earlier look. It derives the physical path of its
// target itself, once (open_target), opens exactly that path without following a link (sys::at_open) and works
// from the descriptor. Inside the project that is always allowed. Outside it only for the physical path that the
// gate judged and let through for this very call, which admit() hands over.
var judged:  u8[>..] = [];   // reach(): the physical path of the file call at the gate
var granted: u8[>..] = [];   // admit(): that path, for the one call that runs next
var outside: u8[>..] = [];   // the physical path outside the project that the last call opened; empty: it stayed inside
// The gate let the call through that reach() or program() was last asked about. Call right before exec.
fn admit() {
    granted.clear(); granted.append(judged); judged.clear();
    prog_granted.clear(); prog_granted.append(prog_judged); prog_judged.clear();
}

// ---- changing a file that is a program ----
// A file with an execute bit is run by something: a git hook, a build script, a command on the PATH. Where git or
// anything else will look for one cannot be worked out from the project, so the rule is about the file: an approval
// given in advance (accept-edits mode, --yes, an allowed tool) never covers changing one. The gate looks (program),
// asks a person or refuses, and hands its yes to the tool the way admit() hands over a path. The tool trusts no
// earlier look: the write itself finds out whether the file it replaces is executable (sys::at_write_guarded), and
// goes ahead only with that yes. A call that no gate judged replaces no executable file.
let ANY_PROGRAM = "*";
var prog_seen:    u8[>..] = [];   // program(): the physical path of the executable file the call at the gate would change
var prog_judged:  u8[>..] = [];   // what the gate approved for that call: a path, ANY_PROGRAM, or nothing
var prog_granted: u8[>..] = [];   // admit(): the same, for the one call that runs next
// The gate's look at a write, edit or multiedit. may: the user allowed changing executable files (--allow
// executables). True if the call needs a person's yes: it would change a file that is executable, whose path goes
// to target, and may is false.
fn program(cfg: const jc::Config&, name: const u8[:], input: const u8[:], may: bool, target: u8[>..]&) -> bool {
    prog_seen.clear(); prog_judged.clear();
    guard is_edit(name) else { return false; }
    if may { prog_judged.append(ANY_PROGRAM); return false; }
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(if input.len == 0 { "{}" } else { input[..] }, doc, dec);
    let fp, ok = json::as_string(json::member(root, "file_path"));
    guard ok else { return false; }   // the tool rejects it
    var path: u8[>..] = []; resolve(cfg, fp, path);
    var wd:   u8[>..] = []; var rel: u8[>..] = []; var err: u8[>..] = [];
    guard tpath::check_write_at(cfg, path, wd, rel, err) else { return false; }   // the tool refuses it
    let at = str(wd, "/", rel);
    let mode = sys::file_mode(at);
    guard mode >= 0 && (mode & 73) != 0 && !::is_dir(at) else { return false; }   // 73: any of the execute bits (0111)
    prog_seen.append(at); target.append(at);
    return true;
}
// A person said yes to the call program() was last asked about.
fn approve_program() { prog_judged.clear(); prog_judged.append(prog_seen); }

// What a read-only call reaches beyond the project, for the permission gate.
let REACH_NONE: i32 = 0;   // nothing: no question
let REACH_PATH: i32 = 1;   // target = physical path outside the working directory, scope = its folder
let REACH_SITE: i32 = 2;   // target = URL, scope = its site (scheme://host[:port])
// Arguments are read exactly as the tool itself reads them. scope is empty when it must not be remembered.
fn reach(cfg: const jc::Config&, name: const u8[:], input: const u8[:], target: u8[>..]&, scope: u8[>..]&) -> i32 {
    judged.clear();
    let is_read = name == "read";
    guard is_read || name == "grep" || name == "glob" || name == "ls" || name == "webfetch" || name == "websearch" else { return REACH_NONE; }
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(if input.len == 0 { "{}" } else { input[..] }, doc, dec);
    guard root else { return REACH_NONE; }   // the tool rejects it as well
    if name == "websearch" {
        let query, ok = json::as_string(json::member(root, "query"));
        guard ok else { return REACH_NONE; }
        target.append(query); scope.append("duckduckgo.com");
        return REACH_SITE;
    }
    if name == "webfetch" {
        let url, ok = json::as_string(json::member(root, "url"));
        guard ok && sys::url_origin(url, scope) != 0 else { return REACH_NONE; }   // t_webfetch refuses these
        target.append(url);
        return REACH_SITE;
    }
    let p, ok = json::as_string(json::member(root, if is_read { "file_path" } else { "path" }));
    if is_read && !ok { return REACH_NONE; }
    var path: u8[>..] = []; resolve(cfg, p, path);
    let in_project = tpath::inside_cwd(cfg, path, target);
    judged.append(target);
    if in_project { return REACH_NONE; }
    if ::is_dir(target) { scope.append(target); }
    else { let k = rfind(target, "/"); scope.append(if k <= 0 { "/" } else { target[..k] }); }
    // Never remember the home folder or anything above it: that would cover ~/.ssh and the like.
    var h0: u8[>..] = []; ::env("HOME", h0);
    var h1: u8[>..] = []; tpath::norm(h0, h1);
    var h:  u8[>..] = []; if !tpath::canon(h1, h) { h.append(h1); }
    if scope == "/" || tpath::under(h, scope) { scope.clear(); }
    return REACH_PATH;
}
// reach() for a call that has run: a file tool answers with what it opened, which a tree that changed meanwhile can
// make differ from what a new look at its arguments finds.
fn reached(cfg: const jc::Config&, name: const u8[:], input: const u8[:], target: u8[>..]&, scope: u8[>..]&) -> i32 {
    guard name == "read" || name == "grep" || name == "glob" || name == "ls" else { return reach(cfg, name, input, target, scope); }
    guard outside.len > 0 else { return REACH_NONE; }
    target.append(outside);
    return REACH_PATH;
}

// A link met where the checked path had none: the tree changed after the check, so nothing is read there.
fn changed(path: const u8[:], out: u8[>..]&) {
    out.append(str("refused: '", path, "' now goes through a symbolic link that was not there when the path was checked; nothing was read"));
}

// Opens what a read-only tool was pointed at (path: absolute, normalized); phys gets its physical path. Returns the
// descriptor, or AT_LINK with the refusal in out, or another negative result of sys::at_open with nothing in out:
// the tool then says in its own words that nothing is there.
fn open_target(cfg: const jc::Config&, path: const u8[:], phys: u8[>..]&, out: u8[>..]&) -> i32 {
    guard tpath::canon(path, phys) else { return tpath::AT_NONE; }   // a link that leads nowhere
    var cw0: u8[>..] = []; tpath::norm(cfg.cwd, cw0);
    var cw:  u8[>..] = [];
    if !(tpath::canon(cw0, cw) && tpath::under(phys, cw)) {
        if phys != granted {
            out.append(str("refused: '", path, "' resolves to '", phys, "' outside the working directory, and that was not approved for this call (it may have changed after the permission check); nothing was read"));
            return tpath::AT_LINK;
        }
        outside.append(phys);
    }
    let fd = sys::at_open(phys);
    if fd == tpath::AT_LINK { changed(path, out); }
    return fd;
}

// First step of edit and multiedit: the confinement check a write gets, then the file's content. A file the tools
// may not write is not read either, so the answer never tells what is in it. False (reason in out) if refused or
// unreadable. root/rel name the checked file for the sys::at_* calls (see tpath::check_write_at).
fn read_target(cfg: const jc::Config&, path: const u8[:], root: u8[>..]&, rel: u8[>..]&, data: u8[>..]&, out: u8[>..]&) -> bool {
    if !tpath::check_write_at(cfg, path, root, rel, out) { return false; }
    let r = sys::at_read(root, rel, data);
    if r == tpath::AT_LINK { tpath::link_met(path, out); return false; }
    if r != tpath::AT_OK { out.append("cannot read file: "); out.append(path); return false; }
    return true;
}

// Largest cut <= end that does not split a UTF-8 sequence.
fn utf8_cut(s: const u8[:], start: i64, end: i64) -> i64 {
    if end >= s.len { return s.len; }
    if end <= start { return start; }
    if (s[end] & 0xC0) != 0x80 { return end; }
    var k = end;
    while k > start && (s[k] & 0xC0) == 0x80 { k--; }
    if k == start { return start; }
    if (s[k] & 0xC0) == 0x80 { return end; }        // no lead byte in range: leave as is
    return k;
}

// Length of the valid UTF-8 character at s[i], 0 if the bytes there are not one (also overlong forms, surrogates
// and values above U+10FFFF).
fn utf8_len(s: const u8[:], i: i64) -> i64 {
    let c = s[i];
    if c < 0x80 { return 1; }
    var n: i64 = 0; var lo: u8 = 0x80; var hi: u8 = 0xBF;
    if c >= 0xC2 && c <= 0xDF { n = 2; }
    else if c >= 0xE0 && c <= 0xEF { n = 3; if c == 0xE0 { lo = 0xA0; } if c == 0xED { hi = 0x9F; } }
    else if c >= 0xF0 && c <= 0xF4 { n = 4; if c == 0xF0 { lo = 0x90; } if c == 0xF4 { hi = 0x8F; } }
    else { return 0; }
    if i + n > s.len { return 0; }
    if s[i + 1] < lo || s[i + 1] > hi { return 0; }
    var k: i64 = 2;
    while k < n { if (s[i + k] & 0xC0) != 0x80 { return 0; } k++; }
    return n;
}

// Replaces every byte of out that is not part of valid UTF-8 with U+FFFD. A tool result goes into the request as a
// JSON string, and providers reject a request that is not UTF-8: one binary byte would end the session's turn.
fn utf8_clean(out: u8[>..]&) {
    var i: i64 = 0;
    while i < out.len {   // most results are clean: find the first bad byte without copying
        let n = utf8_len(out, i);
        if n == 0 { break; }
        i += n;
    }
    guard i < out.len else { return; }
    var fixed: u8[>..] = [];
    fixed.append(out[..i]);
    while i < out.len {
        let n = utf8_len(out, i);
        if n == 0 { fixed.append("\xEF\xBF\xBD"); i++; }
        else { fixed.append(out[i..i + n]); i += n; }
    }
    out.clear(); out.append(fixed);
}

fn truncate(out: u8[>..]&, start: i64) {
    if out.len - start > MAX_OUT {
        let cut = utf8_cut(out, start, start + MAX_OUT);
        out.resize(cut, 0);
        out.append("\n... (output truncated)");
    }
}

// Output of a command, kept small while it is read: the first and the last KEEP_HALF bytes. What a command prints
// last usually says why it failed, and a command that prints without end must not fill the memory.
let KEEP_HALF:  i64 = 15000;     // 2 * KEEP_HALF = MAX_OUT
let SQUEEZE_AT: i64 = 1048576;   // squeeze when this much has piled up
// Drops the middle of out[start..], adds the number of bytes dropped to `dropped`.
fn squeeze(out: u8[>..]&, start: i64, dropped: i64&) {
    guard out.len - start > 2 * KEEP_HALF else { return; }
    let head_end = utf8_cut(out, start, start + KEEP_HALF);
    var ts = out.len - KEEP_HALF;
    while ts < out.len && (out[ts] & 0xC0) == 0x80 { ts++; }   // not in the middle of a character
    var tail: u8[>..] = []; tail.append(out[ts..]);
    dropped += ts - head_end;
    out.resize(head_end, 0);
    out.append(tail);
}
// Final form: head, a note with the size of what is missing, tail.
fn squeeze_end(out: u8[>..]&, start: i64, dropped0: i64) {
    var dropped = dropped0;
    squeeze(out, start, dropped);
    guard dropped > 0 else { return; }
    // after a squeeze the text is exactly head + tail, and the tail is the last KEEP_HALF bytes or a little less
    var ts = out.len - KEEP_HALF;
    if ts < start { ts = start; }
    while ts < out.len && (out[ts] & 0xC0) == 0x80 { ts++; }
    var tail: u8[>..] = []; tail.append(out[ts..]);
    out.resize(ts, 0);
    out.append(str("\n... (output truncated: ", dropped, " bytes left out here) ...\n"));
    out.append(tail);
}

// Last step of write, edit and multiedit: replaces the content `old` of the checked file root/rel with `new`
// (atomic: temp file in the same folder + rename, keeps the mode, creates missing folders), then reports
// "<verb><n><unit><path><warn>" and a diff with 3 lines of context.
fn save_report(path: const u8[:], root: const u8[:], rel: const u8[:], old: const u8[:], new: const u8[:], verb: const u8[:], n: i64, unit: const u8[:], warn: const u8[:], out: u8[>..]&) -> bool {
    let programs = prog_granted == ANY_PROGRAM || prog_granted == str(root, "/", rel);
    let w = sys::at_write_guarded(root, rel, new, 1, if programs { 1 } else { 0 });
    if w == tpath::AT_LINK { tpath::link_met(path, out); return false; }
    if w == tpath::AT_PROGRAM {
        out.append(str("refused: '", path, "' is executable (a program that something may run) and this call was not approved to change it; nothing was written"));
        return false;
    }
    if w != tpath::AT_OK { out.append("cannot write file: "); out.append(path); return false; }
    out.append(verb); format(out, n); out.append(unit); out.append(path); out.append(warn);
    var d: u8[>..] = []; diff::unified(old, new, 3, d);
    if d.len > 0 { out.push('\n'); out.append(d); truncate(out, 0); }
    return true;
}

fn count_occ(hay: const u8[:], needle: const u8[:]) -> i64 {
    var n = 0; var pos = 0;
    loop {
        let k = find(hay[pos..], needle);
        if k < 0 { break; }
        n++; pos += k + needle.len;
    }
    return n;
}

// Glob match in O((p.len + 1) * (s.len + 1)) time and O(s.len + 1) space.
fn glob_match(p: const u8[:], s: const u8[:]) -> bool {
    // reachable[j] says that the processed pattern matches s[..j].
    var reachable: u8[>..] = [];
    reachable.resize(s.len + 1, 0);
    reachable[0] = 1;
    var i = 0;
    while i < p.len {
        let c = p[i];
        i++;
        if c == '*' {
            let deep = i < p.len && p[i] == '*';
            if deep { i++; }
            if deep && i < p.len && p[i] == '/' {
                // "**/" keeps existing offsets (zero directories) and can end at any later slash.
                i++;
                var seen = false;
                for j in 0..s.len {
                    if reachable[j] != 0 { seen = true; }
                    if seen && s[j] == '/' { reachable[j + 1] = 1; }
                }
            } else {
                // Scan forward to extend each reachable offset across bytes the star can consume.
                for j in 0..s.len {
                    if reachable[j] != 0 && (deep || s[j] != '/') { reachable[j + 1] = 1; }
                }
            }
        } else {
            // Scan backward so a literal or '?' consumes exactly one byte.
            var j = s.len;
            while j > 0 {
                let b = s[j - 1];
                reachable[j] = if (c == '?' && b != '/') || c == b { reachable[j - 1] } else { 0 };
                j--;
            }
            reachable[0] = 0;
        }
    }
    return reachable[s.len] != 0;
}

fn basename(s: const u8[:]) -> const u8[:] {
    let k = rfind(s, "/");
    if k < 0 { return s; }
    return s[k + 1..];
}

fn skip_dir(name: const u8[:]) -> bool { return name == ".git" || name == "target" || name == "node_modules"; }

// F sets this to end the walk it is called from: no more files, no more directories listed.
var walk_stop = false;
// Set by the walk when a symbolic link is where it checked or listed a folder or a file: the tree changed under it,
// and it stopped there.
var walk_link = false;
// While F runs: the open folder that holds the file F is called for, and whether that file is a symbolic link
// (to something that is not a folder). F reads the file from there (sys::fd_open), not by its path.
var walk_dfd: i32 = -1;
var walk_sym = false;

// Calls F(full_path, rel_path) for every file under root (iterative walk). root is a physical path: it and the
// folders below it are opened without following a link, and a folder is listed through its descriptor.
fn walk_files<F>(root: const u8[:]) {
    var stack: u8[..1024][>..<] = [];
    var s0:    u8[..1024]       = []; s0.append(""); stack.push(s0);
    walk_stop = false; walk_link = false;
    let base = sys::at_open(root);
    if base == tpath::AT_LINK { walk_link = true; }
    guard base >= 0 else { return; }
    while stack.len > 0 && !walk_stop {
        let rel = stack.pop();
        let dfd = if rel.len == 0 { base } else { sys::fd_open(base, rel) };
        if dfd == tpath::AT_LINK { walk_link = true; break; }
        var ents: u8[>..]         = [];
        var subs: u8[..1024][>..] = [];
        if dfd >= 0 && sys::fd_list(dfd, ents) == 1 {
            each_split(ents, '\n') { e =>
                if e.len > 1 && !walk_stop {
                    let nm = e[1..];
                    var r: u8[..1024] = [];
                    if rel.len > 0 { r.append(rel); r.push('/'); }
                    if r.len + nm.len <= 1024 {
                        r.append(nm);
                        if e[0] == 'd' { if !skip_dir(nm) { subs.push(r); } }
                        else if e[0] != 'L' {   // a link to a folder is not walked into, so link cycles cannot loop forever
                            var full: u8[>..] = []; full.append(root); full.push('/'); full.append(r);
                            walk_dfd = dfd; walk_sym = e[0] == 'l';
                            F(full, r);
                        }
                    }
                }
            };
        }
        if dfd != base { sys::fd_close(dfd); }
        // push in reverse so traversal stays sorted
        var i = subs.len - 1;
        while i >= 0 { stack.push(subs[i]); i--; }
    }
    walk_dfd = -1;
    sys::fd_close(base);
}

// ---- tools ----

var bash_exit: i32 = -1;   // exit code of the last bash call, -1 before it is known
fn t_bash(cfg: const jc::Config&, root: json::Node?, out: u8[>..]&) -> bool {
    let cmd, ok = json::as_string(json::member(root, "command"));
    if !ok || cmd.len == 0 { out.append("missing 'command'"); return false; }
    var to, has = json::as_i64(json::member(root, "timeout_ms"));
    if !has || to <= 0 { to = 120000; }
    let start = out.len;
    var code:    i32 = -1; bash_exit = -1;
    var dropped: i64 = 0;
    let started = sys::run_start(cmd, cfg.cwd, to, out);
    if started == 0 {
        // poll_cancel also passes typed keys to the composer and redraws. It consumes Esc, so the kill happens here.
        while sys::run_step(50, out) != 0 {
            if ui::poll_cancel() { sys::run_kill(); break; }
            if out.len - start > SQUEEZE_AT { squeeze(out, start, dropped); }
        }
        code = sys::run_end(out);
    }
    if sys::run_cancelled() != 0 { sys::tool_cancelled = true; }
    squeeze_end(out, start, dropped);
    if code == 124 { out.append("\n[timed out after "); format(out, to); out.append(" ms]"); return false; }
    bash_exit = code;
    if code != 0 { out.append("\n[exit code "); format(out, code); out.push(']'); }
    if out.len == start { out.append("(no output)"); }
    return true;
}

fn t_read(cfg: const jc::Config&, root: json::Node?, out: u8[>..]&) -> bool {
    let fp, ok = json::as_string(json::member(root, "file_path"));
    if !ok { out.append("missing 'file_path'"); return false; }
    var path: u8[>..] = []; resolve(cfg, fp, path);
    var phys: u8[>..] = [];
    let fd = open_target(cfg, path, phys, out);
    if fd == tpath::AT_LINK { return false; }
    var data: u8[>..] = [];
    let got = if fd >= 0 { sys::fd_read(fd, -1, data) } else { -1 };
    sys::fd_close(fd);
    if got < 0 { out.append("cannot read file: "); out.append(path); return false; }
    var sl, h1 = json::as_i64(json::member(root, "start_line"));
    if !h1 || sl < 1 { sl = 1; }
    var lim, h2 = json::as_i64(json::member(root, "limit"));
    if !h2 || lim <= 0 { lim = 2000; }
    let start = out.len;
    var ln = 0; var shown = 0; var full = false;
    let body = if data.len > 0 && data[data.len - 1] == '\n' { data[..data.len - 1] } else { data[..] };
    if data.len > 0 { each_split(body, '\n') { line =>
        ln++;
        // whole lines only, so that the note below can name the line to read on from; one line longer than the
        // limit is cut by truncate
        if ln >= sl && shown < lim && !full {
            if shown > 0 && out.len - start + line.len + 8 > MAX_OUT { full = true; }
            else {
                format_int(out, ln, 10, 6, ' '); out.push('\t'); out.append(line); out.push('\n');
                shown++;
            }
        }
    }; }
    truncate(out, start);
    if shown == 0 { out.append("(no lines in range; file has "); format(out, ln); out.append(" lines)"); }
    else if sl + shown - 1 < ln {   // never silent about the rest of the file
        out.append(str("[lines ", sl, "-", sl + shown - 1, " of ", ln, " shown; read on with start_line ", sl + shown, "]"));
    }
    return true;
}

fn t_write(cfg: const jc::Config&, root: json::Node?, out: u8[>..]&) -> bool {
    let fp, ok = json::as_string(json::member(root, "file_path"));
    let content, ok2 = json::as_string(json::member(root, "content"));
    if !ok || !ok2 { out.append("missing 'file_path' or 'content'"); return false; }
    var path: u8[>..] = []; resolve(cfg, fp, path);
    var wd:   u8[>..] = []; var rel: u8[>..] = [];
    if !tpath::check_write_at(cfg, path, wd, rel, out) { return false; }
    var old: u8[>..] = [];
    let was = sys::at_read(wd, rel, old);
    if was == tpath::AT_LINK { tpath::link_met(path, out); return false; }
    var warn: u8[>..] = [];
    undo::record(cfg, path, was, old, warn);
    return save_report(path, wd, rel, old, content, if was == tpath::AT_OK { "wrote " } else { "created " }, content.len, " bytes to ", warn, out);
}

fn t_edit(cfg: const jc::Config&, root: json::Node?, out: u8[>..]&) -> bool {
    let fp, ok = json::as_string(json::member(root, "file_path"));
    let olds, ok2 = json::as_string(json::member(root, "old_string"));
    let news, ok3 = json::as_string(json::member(root, "new_string"));
    if !ok || !ok2 || !ok3 { out.append("missing 'file_path', 'old_string' or 'new_string'"); return false; }
    let all, _h = json::as_bool(json::member(root, "replace_all"));
    var path: u8[>..] = []; resolve(cfg, fp, path);
    var wd:   u8[>..] = []; var rel: u8[>..] = [];
    var data: u8[>..] = [];
    if !read_target(cfg, path, wd, rel, data, out) { return false; }
    var res: u8[>..] = []; res.append(data);
    var err: u8[>..] = [];
    let n = apply_edit(res, olds, news, all, err);
    if n == 0 { out.append(err); out.append(" in "); out.append(path); return false; }
    var warn: u8[>..] = [];
    undo::record(cfg, path, tpath::AT_OK, data, warn);
    return save_report(path, wd, rel, data, res, "replaced ", n, " occurrence(s) in ", warn, out);
}

// Bytes of one file a grep reads (and searches) at most. A 54 MB binary would otherwise be read whole just
// to be thrown away by the binary probe; real source files are far smaller.
let GREP_READ_MAX: i64 = 4194304;
var grep_part_n: i64     = 0;    // files of the current grep that were longer than that, and so only partly searched
var grep_part:   u8[>..] = [];   // the first few of them, ", "-separated

fn grep_line(out: u8[>..]&, hits: i64&, shown: const u8[:], ln: i64, line: const u8[:]) {
    out.append(shown); out.push(':'); format(out, ln); out.push(':');
    let l2 = if line.len > 0 && line[line.len - 1] == '\r' { line[..line.len - 1] } else { line };
    out.append(l2[..utf8_cut(l2, 0, min(300, l2.len))]); out.push('\n');
    hits++;
}

// Searches the open file fd and closes it. A negative fd is a file that could not be opened: nothing to search.
fn grep_file(fd: i32, shown: const u8[:], query: const u8[:], use_re: bool, re: regex::Regex&, out: u8[>..]&, hits: i64&) {
    guard fd >= 0 else { return; }
    var data: u8[>..] = [];
    let got = sys::fd_read(fd, GREP_READ_MAX, data);   // bounded: never the whole huge file
    sys::fd_close(fd);
    guard got >= 0 else { return; }
    let probe = if data.len > 8000 { data[..8000] } else { data[..] };
    if find(probe, "\x00") >= 0 { return; }   // binary
    if data.len >= GREP_READ_MAX {
        grep_part_n++;
        if grep_part_n <= 5 { if grep_part.len > 0 { grep_part.append(", "); } grep_part.append(shown); }
    }
    if !use_re {
        // Plain substring: skip files with no hit in one buffer-wide search; only then walk the lines to
        // number and print the matches, stopping as soon as out is full (or no match is left).
        guard find(data, query) >= 0 else { return; }
        var ln:  i64 = 1;
        var pos: i64 = 0;
        while pos < data.len {
            let nl = find(data[pos..], "\n");
            let end = if nl < 0 { data.len } else { pos + nl };
            if find(data[pos..end], query) >= 0 {
                if out.len >= MAX_OUT { return; }
                grep_line(out, hits, shown, ln, data[pos..end]);
            }
            if nl < 0 { break; }
            pos = end + 1; ln++;
        }
        return;
    }
    var ln = 0;
    var stopped = false;
    each_split(data, '\n') { line =>
        if !stopped {
            ln++;
            if out.len >= MAX_OUT { stopped = true; }
            else if regex::matches(re, line) { grep_line(out, hits, shown, ln, line); }
        }
    };
}

fn t_grep(cfg: const jc::Config&, root: json::Node?, out: u8[>..]&) -> bool {
    let q, ok = json::as_string(json::member(root, "query"));
    if !ok || q.len == 0 { out.append("missing 'query'"); return false; }
    let p, _hp = json::as_string(json::member(root, "path"));
    let use_re, _hr = json::as_bool(json::member(root, "regex"));
    let g, has_glob = json::as_string(json::member(root, "glob"));
    var base: u8[>..] = []; resolve(cfg, p, base);
    var err:  u8[>..] = [];
    let re = regex::compile(if use_re { q } else { "x" }, err);
    if err.len > 0 { out.append(err); return false; }
    let start = out.len;
    var hits = 0;
    grep_part_n = 0; grep_part.clear();
    var phys: u8[>..] = [];
    let fd = open_target(cfg, base, phys, out);
    if fd == tpath::AT_LINK { return false; }
    if fd == tpath::AT_NONE { out.append("no such path: "); out.append(base); return false; }
    if fd >= 0 && sys::fd_kind(fd) != 2 {
        grep_file(fd, base, q, use_re, re, out, hits);
    } else if fd >= 0 || fd == tpath::AT_SHUT_DIR {
        sys::fd_close(fd);
        var cw0: u8[>..] = []; tpath::norm(cfg.cwd, cw0);
        var cw:  u8[>..] = [];
        let has_cw = tpath::canon(cw0, cw);
        walk_files(phys) { full, rel =>
            if !has_glob || g.len == 0 || glob_match(g, rel) || glob_match(g, basename(rel)) {
                var f: i32 = tpath::AT_NONE;
                if !walk_sym { f = sys::fd_open(walk_dfd, basename(rel)); }
                else {
                    // a file symlink may point anywhere: read it only if it stays in the searched folder or the
                    // project, and then as the physical path that was judged, not by the link's name
                    var rf: u8[>..] = [];
                    if sys::realpath(full, rf) && (tpath::under(rf, phys) || (has_cw && tpath::under(rf, cw))) { f = sys::at_open(rf); }
                }
                if f == tpath::AT_LINK { walk_link = true; walk_stop = true; }
                grep_file(f, rel, q, use_re, re, out, hits);
                if out.len - start >= MAX_OUT { walk_stop = true; }   // output is truncated from here on
            }
        };
        if walk_link { out.resize(start, 0); changed(base, out); return false; }
    }   // a file that cannot be opened has no matches
    truncate(out, start);
    if hits == 0 { out.append("no matches"); }
    if grep_part_n > 0 {   // "no matches" must not be read as "not in these files"
        out.append(str("\n[only the first 4 MB of ", grep_part_n, " large file", if grep_part_n == 1 { " was" } else { "s were" }, " searched: ", grep_part, if grep_part_n > 5 { ", ..." } else { "" }, "]"));
    }
    return true;
}

fn t_glob(cfg: const jc::Config&, root: json::Node?, out: u8[>..]&) -> bool {
    let pat, ok = json::as_string(json::member(root, "pattern"));
    if !ok || pat.len == 0 { out.append("missing 'pattern'"); return false; }
    let p, _hp = json::as_string(json::member(root, "path"));
    var base: u8[>..] = []; resolve(cfg, p, base);
    var phys: u8[>..] = [];
    let fd = open_target(cfg, base, phys, out);
    if fd == tpath::AT_LINK { return false; }
    let is_dir = fd == tpath::AT_SHUT_DIR || (fd >= 0 && sys::fd_kind(fd) == 2);
    sys::fd_close(fd);
    if !is_dir { out.append("not a directory: "); out.append(base); return false; }
    let by_name = find(pat, "/") < 0;
    let start = out.len;
    var n = 0;
    walk_files(phys) { full, rel =>
        let m = if by_name { glob_match(pat, basename(rel)) } else { glob_match(pat, rel) };
        if m { out.append(rel); out.push('\n'); n++; }
        if out.len - start >= MAX_OUT { walk_stop = true; }
    };
    if walk_link { out.resize(start, 0); changed(base, out); return false; }
    truncate(out, start);
    if n == 0 { out.append("no files matched"); }
    return true;
}

fn t_ls(cfg: const jc::Config&, root: json::Node?, out: u8[>..]&) -> bool {
    let p, _hp = json::as_string(json::member(root, "path"));
    var base: u8[>..] = []; resolve(cfg, p, base);
    var phys: u8[>..] = [];
    let fd = open_target(cfg, base, phys, out);
    if fd == tpath::AT_LINK { return false; }
    var ents: u8[>..] = [];
    let listed = fd >= 0 && sys::fd_list(fd, ents) == 1;
    sys::fd_close(fd);
    if !listed { out.append("cannot list directory: "); out.append(base); return false; }
    let start = out.len;
    each_split(ents, '\n') { e =>
        if e.len > 1 {
            out.append(e[1..]);
            if e[0] == 'd' || e[0] == 'L' { out.push('/'); }
            out.push('\n');
        }
    };
    truncate(out, start);
    if out.len == start { out.append("(empty)"); }
    return true;
}

fn list_todos(out: u8[>..]&) {
    if todos.len == 0 { out.append("(no todos)"); return; }
    for t in todos {
        let mark = if t.status == "completed" { "[x]" } else if t.status == "in_progress" { "[~]" } else { "[ ]" };
        out.append(mark); out.push(' '); format(out, t.id); out.append(". "); out.append(t.content); out.push('\n');
    }
}

fn t_todo(root: json::Node?, out: u8[>..]&) -> bool {
    let action, ok = json::as_string(json::member(root, "action"));
    if !ok { out.append("missing 'action'"); return false; }
    let content, hc = json::as_string(json::member(root, "content"));
    let status, hs = json::as_string(json::member(root, "status"));
    if hs && status != "pending" && status != "in_progress" && status != "completed" {
        out.append("invalid status: "); out.append(status); return false;
    }
    let kept = content[..utf8_cut(content, 0, min(1024, content.len))];   // what fits a Todo
    if action == "add" {
        if !hc || content.len == 0 { out.append("missing 'content'"); return false; }
        var t = Todo { id: todo_next, turn: todo_turn, status: [], content: [] };
        todo_next++;
        t.status.append(if hs { status } else { "pending" });
        t.content.append(kept);
        todos.push(t);
    } else if action == "update" {
        let id, hi = json::as_i64(json::member(root, "id"));
        if !hi { out.append("missing 'id'"); return false; }
        var found = false;
        for &t in todos {
            if t.id == id {
                found = true; t.turn = todo_turn;
                if hs { t.status.clear(); t.status.append(status); }
                if hc && content.len > 0 { t.content.clear(); t.content.append(kept); }
            }
        }
        if !found { out.append("no todo with id "); format(out, id); return false; }
    } else if action != "list" {
        out.append("unknown action: "); out.append(action); return false;
    }
    list_todos(out);
    return true;
}

// "\n" -> "\r\n" (lone \n only).
fn to_crlf(s: const u8[:], out: u8[>..]&) {
    for i in 0..s.len {
        if s[i] == '\n' && (i == 0 || s[i - 1] != '\r') { out.push('\r'); }
        out.push(s[i]);
    }
}

// One exact replacement step on buf (in place). Returns occurrences replaced; 0 + message in err on failure.
// If buf uses CRLF line endings and old_string has bare LFs, old/new are converted to CRLF.
// new_string is normalized to the line endings old_string ends up with, so edits never mix CRLF and LF.
fn apply_edit(buf: u8[>..]&, olds0: const u8[:], news0: const u8[:], all: bool, err: u8[>..]&) -> i64 {
    if olds0.len == 0 { err.append("old_string must not be empty"); return 0; }
    if olds0 == news0 { err.append("old_string and new_string are identical"); return 0; }
    var ob: u8[>..] = []; var nb: u8[>..] = [];
    if find(buf, "\r\n") >= 0 && find(olds0, "\n") >= 0 && find(olds0, "\r\n") < 0 && count_occ(buf, olds0) == 0 {
        to_crlf(olds0, ob); to_crlf(news0, nb);
    } else if find(olds0, "\r\n") >= 0 {
        ob.append(olds0); to_crlf(news0, nb);
    } else { ob.append(olds0); nb.append(news0); }
    let olds = ob[..]; let news = nb[..];
    let n = count_occ(buf, olds);
    if n == 0 { err.append("old_string not found"); return 0; }
    if n > 1 && !all { err.append("old_string occurs "); format(err, n); err.append(" times; add context to make it unique or set replace_all"); return 0; }
    var res: u8[>..] = [];
    if all { format_replaced(res, buf, olds, news); }
    else { let k = find(buf, olds); res.append(buf[..k]); res.append(news); res.append(buf[k + olds.len..]); }
    buf.clear(); buf.append(res);
    return if all { n } else { 1 };
}

fn t_multiedit(cfg: const jc::Config&, root: json::Node?, out: u8[>..]&) -> bool {
    let fp, ok = json::as_string(json::member(root, "file_path"));
    if !ok { out.append("missing 'file_path'"); return false; }
    let edits = json::member(root, "edits");
    guard edits else { out.append("missing 'edits'"); return false; }
    var path: u8[>..] = []; resolve(cfg, fp, path);
    var wd:   u8[>..] = []; var rel: u8[>..] = [];
    var data: u8[>..] = [];
    if !read_target(cfg, path, wd, rel, data, out) { return false; }
    var buf: u8[>..] = []; buf.append(data);
    var n = 0; var failed = false; var err: u8[>..] = [];
    json::each(edits) { e =>
        if !failed {
            n++;
            let o, h1 = json::as_string(json::member(e, "old_string"));
            let w, h2 = json::as_string(json::member(e, "new_string"));
            let all, _h = json::as_bool(json::member(e, "replace_all"));
            if !h1 || !h2 { failed = true; err.append("missing old_string/new_string"); }
            else if apply_edit(buf, o, w, all, err) == 0 { failed = true; }
        }
    };
    if failed { out.append("edit "); format(out, n); out.append(" failed: "); out.append(err); out.append(" (no changes written to "); out.append(path); out.push(')'); return false; }
    if n == 0 { out.append("missing or empty 'edits'"); return false; }
    var warn: u8[>..] = [];
    undo::record(cfg, path, tpath::AT_OK, data, warn);
    return save_report(path, wd, rel, data, buf, "applied ", n, " edit(s) to ", warn, out);
}

let WEB_MAX: i64 = 50000;

fn lower_eq(s: const u8[:], at: i64, word: const u8[:]) -> bool {
    if at + word.len > s.len { return false; }
    for i in 0..word.len {
        var c = s[at + i]; if c >= 'A' && c <= 'Z' { c = c + 32; }
        if c != word[i] { return false; }
    }
    return true;
}

// lower_eq for a tag name: the next byte must end the name (not a letter or digit), so "<head" does not match "<header".
fn tag_eq(s: const u8[:], at: i64, word: const u8[:]) -> bool {
    guard lower_eq(s, at, word) else { return false; }
    let e = at + word.len;
    if e >= s.len { return true; }
    let c = s[e] | 32;
    return !((c >= 'a' && c <= 'z') || (s[e] >= '0' && s[e] <= '9'));
}

fn is_block_tag(h: const u8[:], i: i64) -> bool {
    for t in ["<p", "</p", "<br", "<div", "</div", "<li", "<tr", "</tr", "<hr", "<h1", "<h2", "<h3", "<h4", "<h5", "<h6", "</h1", "</h2", "</h3", "</h4", "</h5", "</h6"] {
        if tag_eq(h, i, t) { return true; }
    }
    return false;
}

// Crude HTML -> text: drops script/style/head content, tags and comments, decodes a few entities, squeezes blank lines.
fn html_to_text(h: const u8[:], out: u8[>..]&) {
    let o0 = out.len;   // the cap is on the text this call adds, not on what was appended before it
    var i = 0; var nl = 0; var sp = false;
    while i < h.len {
        let c = h[i];
        if c == '<' {
            if lower_eq(h, i, "<!--") { let k = find(h[i..], "-->"); i = if k < 0 { h.len } else { i + k + 3 }; continue; }
            var skipped = false;
            for tag in ["script", "style", "head", "noscript", "svg"] {
                if !skipped && tag_eq(h, i + 1, tag) {
                    let close = str("</", tag);
                    var j = i + 1; var found = -1;
                    while j < h.len { if tag_eq(h, j, close) { found = j; break; } j++; }
                    i = if found < 0 { h.len } else { found + close.len };
                    let g = if i < h.len { find(h[i..], ">") } else { -1 };
                    if g >= 0 { i += g + 1; }
                    skipped = true;
                }
            }
            if skipped { continue; }
            let isblk = is_block_tag(h, i);
            let k = find(h[i..], ">");
            i = if k < 0 { h.len } else { i + k + 1 };
            if isblk && nl < 2 && out.len > 0 { out.push('\n'); nl++; sp = false; }
            else if !isblk { sp = true; }
            continue;
        }
        if c == '\n' || c == '\r' || c == '\t' || c == ' ' { sp = true; i++; continue; }
        if sp && nl == 0 && out.len > 0 { out.push(' '); }
        sp = false; nl = 0;
        if c == '&' {
            var done = false;
            for pair in [["&amp;", "&"], ["&lt;", "<"], ["&gt;", ">"], ["&quot;", "\""], ["&#39;", "'"], ["&nbsp;", " "]] {
                if !done && lower_eq(h, i, pair[0]) { out.append(pair[1]); i += pair[0].len; done = true; }
            }
            if done { continue; }
        }
        out.push(c); i++;
        if out.len - o0 > WEB_MAX { break; }
    }
}

fn t_webfetch(root: json::Node?, out: u8[>..]&) -> bool {
    let url, ok = json::as_string(json::member(root, "url"));
    if !ok || url.len == 0 { out.append("missing 'url'"); return false; }
    if !starts_with(url, "http://") && !starts_with(url, "https://") { out.append("url must start with http:// or https://"); return false; }
    var body: u8[>..] = [];
    // Only this site was approved, so a redirect is followed on the same site and reported otherwise.
    var site: u8[>..] = [];
    if sys::url_origin(url, site) == 0 { out.append("invalid url"); return false; }
    var cur:    u8[>..] = []; cur.append(url);
    var status: i32     = 0;
    var hops = 0;
    loop {
        var to: u8[>..] = [];
        body.clear();
        status = sys::http_get1(cur, "User-Agent: jgoose/0.2\nAccept: text/html,text/plain,*/*", 30, body, to);
        if to.len == 0 { break; }
        var next: u8[>..] = [];
        if sys::url_origin(to, next) == 0 || next != site {
            out.append(str(site, " redirects to ", to, " on another site, which was not fetched. Call webfetch with that URL if you need it."));
            return false;
        }
        hops++;
        if hops > 10 { out.append("too many redirects"); return false; }
        cur.clear(); cur.append(to);
    }
    if status < 200 || status >= 400 {
        out.append("fetch failed (status "); format(out, status); out.append("): ");
        out.append(body[..utf8_cut(body, 0, min(500, body.len))]);
        return false;
    }
    let start = out.len;
    let probe = if body.len > 2000 { body[..2000] } else { body[..] };
    if find(probe, "<html") >= 0 || find(probe, "<HTML") >= 0 || find(probe, "<!") >= 0 || find(probe, "<body") >= 0 {
        var ts = find(body, "<title"); if ts < 0 { ts = find(body, "<TITLE"); }
        if ts >= 0 {
            let gt = find(body[ts..], ">");
            let te = if gt >= 0 { find(body[ts + gt..], "</") } else { -1 };
            if te > 1 { out.append("Title: "); out.append(trim(body[ts + gt + 1..ts + gt + te])); out.append("\n\n"); }
        }
        html_to_text(body, out);
    } else { out.append(body[..utf8_cut(body, 0, min(WEB_MAX, body.len))]); }
    if out.len - start > WEB_MAX { out.resize(utf8_cut(out, start, start + WEB_MAX), 0); out.append("\n... (truncated at 50KB)"); }
    if out.len == start { out.append("(empty response)"); }
    return true;
}

// TUI todo strip: one "[ ] / [~] / [x] text" line per todo added or updated in this turn. Models often leave the last
// tasks of a turn unticked, and those must not come back later.
fn todo_lines(out: u8[>..]&) {
    for t in todos {
        guard t.turn == todo_turn else { continue; }
        out.append(if t.status == "completed" { "[x] " } else if t.status == "in_progress" { "[~] " } else { "[ ] " });
        out.append(t.content); out.push('\n');
    }
}

// Executes tool `name` with JSON object `input`. Appends output to out.
// Returns true on success, false if the result is an error (out holds the message).
fn exec(cfg: const jc::Config&, name: const u8[:], input: const u8[:], out: u8[>..]&) -> bool {
    outside.clear();
    let ok = run_tool(cfg, name, input, out);
    granted.clear(); prog_granted.clear();   // what the gate approved was this one call
    return ok;
}
fn run_tool(cfg: const jc::Config&, name: const u8[:], input: const u8[:], out: u8[>..]&) -> bool {
    if mcp::owns(name) { return mcp::exec(cfg, name, input, out); }
    if name == mcpload::NAME && mcpload::on() { return mcpload::exec(input, out); }
    if name == "subagent" { return subagent::exec(cfg, input, out); }
    var doc:     json::Node[>..] = [];
    var decoded: u8[>..]         = [];
    let text = if input.len == 0 { "{}" } else { input[..] };
    let root, err = json::parse(text, doc, decoded);
    guard root else { out.append("invalid tool input: "); out.append(err); return false; }
    if name == "bash" { return t_bash(cfg, root, out); }
    if name == "read" { return t_read(cfg, root, out); }
    if name == "write" { return t_write(cfg, root, out); }
    if name == "edit" { return t_edit(cfg, root, out); }
    if name == "multiedit" { return t_multiedit(cfg, root, out); }
    if name == "webfetch" { return t_webfetch(root, out); }
    if name == "websearch" { return websearch::run(root, out); }
    if name == "grep" { return t_grep(cfg, root, out); }
    if name == "glob" { return t_glob(cfg, root, out); }
    if name == "ls" { return t_ls(cfg, root, out); }
    if name == "todo" { return t_todo(root, out); }
    out.append("unknown tool: "); out.append(name);
    return false;
}
