// Session-local workspace snapshots. Never run git or read files from the draw loop.
namespace desk;
import std;
import src.look;
import src.tui_lanes;

// One row per changed file: the line counts add up over its edits, the preview is the latest edit.
struct Change { plus: i64, minus: i64, label: u8[..256], preview: u8[..2048], path: u8[..1024] }
var edits:    Change[>..];
var tests:    u8[>..];
var selected: i64 = 0;
var agent:    i64 = 0;
var agents:   u8[>..];
// One log per lane in the current batch; only record actual state transitions.
struct Lane { state: u8[..4], events: u8[..160] }
var logs: Lane[>..];
var batch = false;
var expanded = false;
var show_edits = false;
var show_agents = true;
fn panel_visible() -> bool { return if look::workspace == look::MINIMAL { show_edits } else { show_agents }; }
fn set_panel(on: bool) { if look::workspace == look::MINIMAL { show_edits = on; } else { show_agents = on; } }

fn clear() {
    edits.clear(); tests.clear(); agents.clear(); logs.clear(); batch = false; selected = 0; agent = 0;
}

// Added and removed lines of the unified diff in a tool's output (text before the first hunk is ignored).
fn delta(text: const u8[:]) -> i64, i64 {
    var plus: i64 = 0; var minus: i64 = 0; var hunk = false;
    each_split(text, '\n') {
        if starts_with(it, "@@ ") { hunk = true; }
        else if hunk && starts_with(it, "+") { plus++; }
        else if hunk && starts_with(it, "-") { minus++; }
    };
    return plus, minus;
}
// Added and removed lines over all changed files.
fn totals() -> i64, i64 {
    var plus: i64 = 0; var minus: i64 = 0;
    for i in 0..edits.len { plus += edits[i].plus; minus += edits[i].minus; }
    return plus, minus;
}

// Keep only recent tool previews, including for turns before a view switch.
fn record(name: const u8[:], label: const u8[:], preview: const u8[:], ok: bool, testing: bool, plus: i64 = 0, minus: i64 = 0, path: const u8[:] = "") {
    if testing {
        var prev: u8[>..] = []; prev.append(tests); tests.clear();
        tests.append(if ok { "✓ " } else { "✗ " }); tests.append(label); tests.push('\n');
        var n = 0;
        each_split(prev, '\n') { if it.len > 0 && n < 3 { tests.append(it); tests.push('\n'); n++; } };
    }
    guard ok && (name == "edit" || name == "write" || name == "multiedit");
    // Another edit of a listed file replaces its row and moves it to the end. The label can be cut, the path is not.
    let whole = if path.len > 0 { path } else { label };
    let key = whole[max(whole.len - 1024, 0)..];
    var p = plus; var m = minus;
    var at: i64 = -1;
    for i in 0..edits.len { if edits[i].path[..] == key { at = i; } }
    if at >= 0 {
        p += edits[at].plus; m += edits[at].minus;
        let from = at + 1;
        for i in from..edits.len { edits[i - 1] = edits[i]; }
        edits.resize(edits.len - 1);
    }
    if edits.len == 32 {
        for i in 1..edits.len { edits[i - 1] = edits[i]; }
        edits.resize(31);
    }
    var e = Change { plus: p, minus: m, label: [], preview: [], path: [] };
    for c in label[..min(256, label.len)] { e.label.push(c); }
    for c in key { e.path.push(c); }
    for c in preview[..min(2048, preview.len)] { e.preview.push(c); }
    edits.push(e); selected = edits.len - 1;
}

fn count_agents() -> i64 {
    let r, o, e, q = tlane::counts(agents);
    return r + o + e + q + tlane::stopped(agents);
}
fn publish(text: const u8[:]) {
    if !batch { logs.clear(); agent = 0; }
    batch = text.len > 0;
    if batch { agents.clear(); agents.append(text); agent = min(agent, max(count_agents() - 1, 0)); }
    else {
        // A batch can end early on cancellation. Do not leave stale running rows, and do not call them failed.
        var last: u8[>..] = []; last.append(agents); agents.clear();
        each_split(last, '\n') {
            if it.len > 0 {
                let state, rest, _f = split_once(it, '\t');
                agents.append(if state == "run" || state == "wait" { "stop" } else { state });
                agents.push('\t'); agents.append(rest); agents.push('\n');
            }
        };
    }
    var i = 0;
    each_split(agents, '\n') {
        if it.len > 0 {
            let state, rest, _s = split_once(it, '\t');
            let _label, tail, _d = split_once(rest, '\t');
            let secs, _cost, _t = split_once(tail, '\t');
            if logs.len <= i { logs.push(Lane { state: [], events: [] }); }
            if logs[i].state[..] != state {
                logs[i].state.clear();
                for c in state[..min(state.len, 4)] { logs[i].state.push(c); }
                let verb = if state == "wait" { "Queued" } else if state == "run" { "Running" } else if state == "ok" { "Completed" } else if state == "stop" { "Stopped" } else { "Failed" };
                for c in str(secs, "s  ", verb, "\n") { if logs[i].events.len < 160 { logs[i].events.push(c); } }
            }
            i++;
        }
    };
}
fn cycle(dir: i64) {
    let n = if look::workspace == look::MINIMAL { edits.len } else { count_agents() };
    guard n > 0;
    if look::workspace == look::MINIMAL { selected = (selected + dir + n) % n; }
    else { agent = (agent + dir + n) % n; }
}
