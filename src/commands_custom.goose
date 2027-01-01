// Custom slash commands (markdown prompt files) and /export. OWNER: slash-commands lane.
namespace cmdx;
import std;
import os;
import src.types;
import src.ui;
import src.agent_memory;
import src.tools_path;

let USER:    i32 = 1;   // where a command comes from: the user's own directory
let PROJECT: i32 = 2;   // or a directory of the project

// Search order: the user's own directory first, then the project's; the first file found for a name wins. So a
// repository cannot replace a command the user saved under the same name. Only the first entry is the user's.
fn dirs(cfg: const jc::Config&, out: u8[>..]&) {
    out.append(str(cfg.home, "/commands\n", cfg.cwd, "/.jgoose/commands\n", cfg.cwd, "/.claude/commands\n"));
}

// Splits an optional "---\n...\n---" frontmatter off text. desc gets "description:"; body gets the rest.
fn parse(text: const u8[:], desc: u8[>..]&, body: u8[>..]&) {
    var rest = text[..];
    if starts_with(text, "---\n") || starts_with(text, "---\r\n") {
        let a = find(text, "\n") + 1;
        let e = find(text[a - 1..], "\n---") - 1;    // from a - 1 so an empty frontmatter ("---\n---") also closes
        if e >= -1 {
            each_split(text[a..a + max(e, 0)], '\n') {
                let k, v, has = split_once(it, ':');
                if has && trim(k) == "description" && desc.len == 0 {
                    var d = trim(v);
                    if d.len >= 2 && (d[0] == '"' || d[0] == '\'') && d[d.len - 1] == d[0] { d = d[1..d.len - 1]; }
                    desc.append(d);
                }
            };
            var s = a + e + 4;
            while s < text.len && text[s] != '\n' { s++; }
            rest = text[min(s + 1, text.len)..];
        }
    }
    body.append(trim(rest));
    if desc.len == 0 {
        var done = false;
        each_split(body, '\n') { let t = trim(it); if !done && t.len > 0 { ui::oneline(desc, t, 60); done = true; } };
    }
}

// Valid command name: letters, digits, '-', '_', ':'.
fn valid(n: const u8[:]) -> bool {
    guard n.len > 0 else { return false; }
    for c in n { guard (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == ':' else { return false; } }
    return true;
}

// Appends "name\torigin\tdescription\n" for every custom command (first definition wins); origin is "user" or "project".
// A project file is read where it really is below the project (amem::read_in), as find_from does; one that leaves
// the project through a symlink is left out (amem::skip has noted it; the caller reports it).
fn list(cfg: const jc::Config&, out: u8[>..]&) {
    var seen: u8[>..] = []; seen.push('\n');
    var ds:   u8[>..] = []; dirs(cfg, ds);
    var rc:   u8[>..] = []; amem::real(cfg.cwd, rc);
    var from = 0;
    each_split(ds, '\n') { guard it.len > 0; let d = it; from++;
        let mine = from == USER;
        var names: u8[>..] = [];
        guard ::list_dir(d, names);
        each_split(names, '\n') {
            guard it.len > 3 && ends_with(it, ".md");
            let n = it[..it.len - 3];
            guard valid(n) && find(seen, str("\n", n, "\n")) < 0;
            let path = str(d, "/", it);
            var text: u8[>..] = [];
            var r = tpath::AT_OK;
            if mine { ::read_file(path, text); } else if ::file_exists(path) { r = amem::read_in(rc, path, text); }
            guard r != tpath::AT_LINK;
            seen.append(n); seen.push('\n');
            var desc: u8[>..] = []; var body: u8[>..] = []; parse(text, desc, body);
            out.append(str(n, if mine { "\tuser\t" } else { "\tproject\t" }, desc, "\n"));
        };
    };
}

// Looks up a custom command; fills body and desc. Returns USER or PROJECT for where it was found, 0 if none.
fn find_from(cfg: const jc::Config&, name: const u8[:], desc: u8[>..]&, body: u8[>..]&) -> i32 {
    guard valid(name) else { return 0; }
    var ds:   u8[>..] = []; dirs(cfg, ds);
    var from: i32     = 0;
    var at:   i32     = 0;
    each_split(ds, '\n') {
        guard from == 0 && it.len > 0;
        at++;
        let path = str(it, "/", name, ".md");
        var text: u8[>..] = [];
        var got = false;
        if at == USER { got = ::read_file(path, text); }
        else if ::file_exists(path) {
            var rc: u8[>..] = []; amem::real(cfg.cwd, rc);
            got = amem::read_in(rc, path, text) == tpath::AT_OK;
        }
        if got { parse(text, desc, body); from = if at == USER { USER } else { PROJECT }; }
    };
    amem::report();
    return from;
}

// Looks up a custom command; fills body and desc. False if none.
fn find_cmd(cfg: const jc::Config&, name: const u8[:], desc: u8[>..]&, body: u8[>..]&) -> bool {
    return find_from(cfg, name, desc, body) != 0;
}

// Replaces $ARGUMENTS with args and $N (N = 1.., all digits) with the Nth whitespace-separated word of args.
fn substitute(body: const u8[:], args: const u8[:], out: u8[>..]&) {
    var words: u8[>..] = [];   // each word followed by '\n'
    each_split(args, ' ') { let t = trim(it); if t.len > 0 { words.append(t); words.push('\n'); } };
    var i = 0;
    while i < body.len {
        if starts_with(body[i..], "$ARGUMENTS") { out.append(args); i += 10; continue; }
        if body[i] == '$' && i + 1 < body.len && body[i + 1] >= '1' && body[i + 1] <= '9' {
            var k: i64 = 0;
            var e = i + 1;
            while e < body.len && body[e] >= '0' && body[e] <= '9' && e - i <= 9 { k = k * 10 + (body[e] - '0'); e++; }
            var j = 1;
            each_split(words, '\n') { if j == k && it.len > 0 { out.append(it); } j++; };
            i = e; continue;
        }
        out.push(body[i]); i++;
    }
}

// ---------- /export ----------

fn fence(out: u8[>..]&, lang: const u8[:], body: const u8[:]) {
    let f = if find(body, "```") >= 0 { "~~~~" } else { "```" };
    out.append(str(f, lang, "\n", trim_end(body), "\n", f, "\n"));
}

// Session as markdown: user/assistant text, tool calls as collapsed <details> with input and output.
fn export_md(cfg: const jc::Config&, history: const jc::Msg[:], out: u8[>..]&) {
    out.append(str("# jgoose session ", cfg.session_id, "\n\nmodel: `", cfg.model, "`\n"));
    var last_role: i64 = -1;
    for m in history {
        var has_text = false;
        for b in m.blocks { if b.kind == jc::TEXT || b.kind == jc::IMAGE || (b.kind == jc::TOOL_USE) { has_text = true; } }
        guard has_text;
        if m.role != last_role {
            out.append(if m.role == jc::USER { "\n## User\n\n" } else { "\n## Assistant\n\n" });
            last_role = m.role;
        }
        for b in m.blocks {
            if b.kind == jc::TEXT && b.text.len > 0 { out.append(trim_end(b.text)); out.append("\n\n"); }
            else if b.kind == jc::IMAGE { out.append(str("*[image: ", b.id, "]*\n\n")); }
            else if b.kind == jc::TOOL_USE {
                var s:   u8[>..] = []; ui::summarize(s, b.text);
                var res: u8[>..] = []; var err = false; var got = false;
                for m2 in history { for r in m2.blocks { if !got && r.kind == jc::TOOL_RESULT && r.id == b.id { res.append(r.text); err = r.is_error; got = true; } } }
                out.append(str("<details>\n<summary>", if err { "✗ " } else { "" }, b.name, ": ", s, "</summary>\n\n**Input**\n\n"));
                fence(out, "json", b.text);
                out.append(if err { "\n**Error**\n\n" } else { "\n**Output**\n\n" });
                fence(out, "", if got { res[..] } else { "(no result)" });
                out.append("\n</details>\n\n");
            }
        }
    }
}

// mkdir -p.
fn make_dirs(dir: const u8[:]) {
    var i: i64 = 1;
    while i <= dir.len { if i == dir.len || dir[i] == '/' { ::make_dir(dir[..i]); } i++; }
}

// Writes the export; path "" means ./jgoose-<session>.md. Appends the written path to `written`.
fn export_file(cfg: const jc::Config&, history: const jc::Msg[:], path: const u8[:], written: u8[>..]&) -> bool {
    if path.len == 0 { written.append(str(cfg.cwd, "/jgoose-", cfg.session_id, ".md")); }
    else if path[0] == '/' { written.append(path); }
    else if path == "~" || starts_with(path, "~/") { var h: u8[>..] = []; ::env("HOME", h); written.append(str(h, path[1..])); }
    else { written.append(str(cfg.cwd, "/", path)); }
    var md: u8[>..] = []; export_md(cfg, history, md);
    let slash = rfind(written, "/");
    if slash > 0 { make_dirs(written[..slash]); }
    return ::write_file(written, md);
}
