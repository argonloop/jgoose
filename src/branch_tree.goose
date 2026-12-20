// /branch support: forking a session at a user message and the branch sidecar files. OWNER: sessions lane (O7).
// Sidecar: <home>/sessions/<child id>.branch holds "<parent id>\t<fork index>\n".
namespace brtree;
import std;
import os;
import src.types;
import src.session;

struct Link { child: u8[..128], parent: u8[..128], at: i64 }

fn sidecar_path(cfg: const jc::Config&, id: const u8[:], out: u8[>..]&) {
    out.append(cfg.home); out.append("/sessions/"); out.append(id); out.append(".branch");
}

fn write_link(cfg: const jc::Config&, child: const u8[:], parent: const u8[:], at: i64) -> bool {
    var p: u8[>..] = []; sidecar_path(cfg, child, p);
    return ::write_file_atomic(p, str(parent, "\t", at, "\n"));
}

// Parses sidecar text into parent id + fork index. False if malformed.
fn parse_link(text: const u8[:], parent: u8[>..]&, at: i64&) -> bool {
    let a, b, ok = split_once(trim(text), '\t');
    guard ok && session::valid_id(a) else { return false; }
    let n, nok = parse_int(trim(b));
    guard nok && n >= 0 else { return false; }
    parent.append(a); at = n;
    return true;
}

fn read_link(cfg: const jc::Config&, child: const u8[:], parent: u8[>..]&, at: i64&) -> bool {
    var p: u8[>..] = []; sidecar_path(cfg, child, p);
    var t: u8[>..] = [];
    guard ::read_file(p, t) else { return false; }
    return parse_link(t, parent, at);
}

fn is_prompt(m: const jc::Msg&) -> bool {
    guard m.role == jc::USER else { return false; }
    for b in m.blocks { if b.kind == jc::TEXT { return true; } }
    return false;
}

fn count_prompts(history: const jc::Msg[:]) -> i64 { var n = 0; for m in history { if is_prompt(m) { n++; } } return n; }

// Copies history up to (and including the reply to) user prompt n into out.
fn cut(history: const jc::Msg[:], n: i64, out: jc::Msg[>..]&) {
    var seen = 0;
    for m in history {
        if is_prompt(m) { seen++; }
        if seen <= n { out.push(copy(m)); }
    }
}

fn all_links(cfg: const jc::Config&, links: Link[>..]&) {
    var names: u8[>..] = [];
    guard ::list_dir(str(cfg.home, "/sessions"), names) else { return; }
    each_split(names, '\n') {
        guard ends_with(it, ".branch") && it.len > 7 && it.len - 7 <= 128;
        let id = it[0..it.len - 7];
        var par: u8[>..] = []; var at: i64 = 0;
        guard read_link(cfg, id, par, at) && par.len <= 128;
        var l = Link { child: [], parent: [], at: at };
        l.child.append(id); l.parent.append(par);
        links.push(l);
    };
}

recursive fn print_tree(links: const Link[:], id: const u8[:], cur: const u8[:], depth: i64, at: i64, out: u8[>..]&) {
    guard depth < 32 else { return; }
    for _ in 0..depth { out.append("  "); }
    out.append(if id == cur { "* " } else { "  " });
    out.append(id);
    if depth > 0 { out.append(str("  (forked at message ", at, ")")); }
    out.push('\n');
    for l in links { if l.parent == id { print_tree(links, l.child, cur, depth + 1, l.at, out); } }
}

// Appends the branch tree containing session `cur`, the current one marked "*".
fn tree(cfg: const jc::Config&, cur: const u8[:], out: u8[>..]&) {
    var root: u8[>..] = []; root.append(cur);
    for _ in 0..64 {
        var par: u8[>..] = []; var at: i64 = 0;
        guard read_link(cfg, root, par, at) else { break; }
        root.clear(); root.append(par);
    }
    var links: Link[>..] = []; all_links(cfg, links);
    print_tree(links, root, cur, 0, 0, out);
}
