// Swarm benchmark harness (not a test): runs one subagent tool call with N tasks. Used by bench/swarm.sh.
// usage: tests/swarm_bench <jgoose-binary> <cwd> <n-tasks> <prompt>
import std;
import os;
import src.types;
import src.subagent;

fn main() {
    let a = args();
    guard a.len >= 5 else { print("usage: swarm_bench <jgoose> <cwd> <n> <prompt>"); exit(2); }
    let n, _ok = parse_int(a[3]);
    var cfg = jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 1000, cwd: [], home: [], session_id: [], auto_approve: true, mode: 0, verbose: false };
    cfg.cwd.append(a[2]); cfg.provider.append("openai"); cfg.model.append("fake-model");
    subagent::exe_override.append(a[1]);
    var q: u8[>..] = []; q.append("{\"tasks\":[");
    for i in 0..n {
        if i > 0 { q.push(','); }
        q.append(str("{\"description\":\"task ", i, "\",\"prompt\":"));
        json_str(q, a[4]); q.push('}');
    }
    q.append("]}");
    let t0 = ::time();
    var out: u8[>..] = [];
    let ok = subagent::exec(cfg, q, out);
    let dt = ::time() - t0;
    var oks = 0; var errs = 0;
    each_split(out, '\n') { if it == "status: ok  cost: $0" || starts_with(it, "status: ok") { oks++; } else if starts_with(it, "status: error") { errs++; } };
    print(str("tasks=", n, " ok=", oks, " err=", errs, " any_ok=", ok, " wall_s=", dt));
    if errs > 0 { print(out); }
}

fn json_str(out: u8[>..]&, s: const u8[:]) {
    out.push('"');
    for c in s { if c == '"' || c == '\\' { out.push('\\'); } out.push(c); }
    out.push('"');
}
