// File index + fuzzy matching for @file mentions. OWNER: tui-window lane.
namespace tf;
import std;
import os;

let MAX_FILES: i64 = 5000;

var files:       u8[>..]; // relative paths, each followed by '\n'
var loaded_root: u8[>..];

fn skip_dir(n: const u8[:]) -> bool {
    return n == ".git" || n == "node_modules" || n == "target" || n == "build" || n == "dist"
        || n == ".build" || n == "out" || n == "__pycache__" || n == ".venv" || n == ".next" || n == ".cache";
}

// Indexes files under root (once per root).
fn load(root: const u8[:]) {
    guard loaded_root[..] != root;
    loaded_root.clear(); loaded_root.append(root);
    files.clear();
    var n = 0;
    var stack: u8[>..] = [];   // relative dirs, each followed by '\n' (a FIFO: shallow files first)
    stack.push('\n');
    var qh = 0;
    while qh < stack.len && n < MAX_FILES {
        var e = qh; while stack[e] != '\n' { e++; }
        var rel: u8[>..] = []; rel.append(stack[qh..e]);
        qh = e + 1;
        var dir: u8[>..] = []; dir.append(root);
        if rel.len > 0 { dir.push('/'); dir.append(rel); }
        var names: u8[>..] = [];
        guard ::list_dir(dir, names) else { continue; }
        each_split(names, '\n') { nm =>
            if nm.len > 0 && n < MAX_FILES {
                var r: u8[>..] = [];
                if rel.len > 0 { r.append(rel); r.push('/'); }
                r.append(nm);
                if ::is_dir(str(dir, "/", nm)) {
                    if !skip_dir(nm) { stack.append(r); stack.push('\n'); }
                } else if nm != ".DS_Store" { files.append(r); files.push('\n'); n++; }
            }
        };
    }
}

fn lc(c: u8) -> u8 { return if c >= 'A' && c <= 'Z' { c + 32 } else { c }; }

// Subsequence match score; -1 if no match. Higher is better.
fn score(path: const u8[:], q: const u8[:]) -> i64 {
    if q.len == 0 { return 1000 - path.len; }
    var qi = 0; var sc = 0; var prev = -2;
    let slash = rfind(path, "/");
    for i in 0..path.len {
        guard qi < q.len else { break; }
        if lc(path[i]) == lc(q[qi]) {
            sc += 10;
            if i == prev + 1 { sc += 15; }
            if i > slash { sc += 5; }
            if i == 0 || path[i - 1] == '/' || path[i - 1] == '_' || path[i - 1] == '-' || path[i - 1] == '.' { sc += 10; }
            prev = i; qi++;
        }
    }
    guard qi == q.len else { return -1; }
    return sc * 100 - path.len;
}

// Best up to `limit` matches for q, "path\n" lines best first.
fn search(q: const u8[:], limit: i64, out: u8[>..]&) -> i64 {
    var best_s: i64[>..] = []; var best_o: i64[>..] = []; var best_e: i64[>..] = [];
    var s = 0;
    for i in 0..files.len {
        guard files[i] == '\n';
        let p = files[s..i];
        let sc = score(p, q);
        if sc >= 0 {
            // insert sorted (descending), keep `limit`
            var k = best_s.len;
            while k > 0 && best_s[k - 1] < sc { k--; }
            if k < limit {
                insert_at(best_s, k, sc); insert_at(best_o, k, s); insert_at(best_e, k, i);
                if best_s.len > limit { best_s.pop(); best_o.pop(); best_e.pop(); }
            }
        }
        s = i + 1;
    }
    for k in 0..best_s.len { out.append(files[best_o[k]..best_e[k]]); out.push('\n'); }
    return best_s.len;
}
