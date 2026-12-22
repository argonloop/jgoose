#!/usr/bin/env python3
"""Speed benchmark: jgoose vs jcode vs pi vs Claude Code.

Measures, per agent:
  startup_ms   `--version` wall time (hyperfine, 3 warmups, 30 runs, mean/median)
  startup_rss  peak RSS of `--version` (/usr/bin/time -l, max of 3)
  turn_s       one headless prompt round trip, "Reply with exactly the word: ok"
               (hyperfine, 1 warmup, N runs), same model family: Claude Haiku 4.5
  turn_rss     peak RSS during that turn (max of 3)
  size_mb      installed size on disk

Usage: bench/bench.py [--turn-runs N] [--out bench/results.json]
Needs: hyperfine, OPENROUTER_API_KEY, and the four agents on PATH (jgoose = ./jgoose of this repo).
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROMPT = "Reply with exactly the word: ok"
OR_MODEL = "anthropic/claude-haiku-4.5"
CWD = tempfile.mkdtemp(prefix="agent-bench-")          # empty project dir: no AGENTS.md / CLAUDE.md
PI_DIR = tempfile.mkdtemp(prefix="pi-agent-dir-")       # clean pi config (env key, no extensions)

def q(s):
    return "'" + s.replace("'", "'\\''") + "'"

AGENTS = [
    {"name": "jgoose", "version": [f"{ROOT}/jgoose", "--version"],
     "turn": f"{ROOT}/jgoose --model {OR_MODEL}@openrouter -p {q(PROMPT)}",
     "size_paths": [f"{ROOT}/jgoose"], "route": "OpenRouter"},
    {"name": "jcode", "version": ["jcode", "--version"],
     "turn": f"jcode -p openrouter -m {OR_MODEL} run {q(PROMPT)}",
     "size_paths": [os.path.realpath(shutil.which("jcode") or "")], "route": "OpenRouter"},
    {"name": "pi", "version": ["pi", "--version"],
     "turn": f"pi -ne --agent-dir {PI_DIR} --provider openrouter --model {OR_MODEL} -p {q(PROMPT)}",
     "size_paths": [os.path.expanduser("~/.pi/agent/install/releases/") + open(os.path.expanduser("~/.pi/agent/install/current-version")).read().strip()],
     "size_note": "+ Node.js runtime", "route": "OpenRouter"},
    {"name": "Claude Code", "version": ["claude", "--version"],
     "turn": f"claude -p {q(PROMPT)} --model haiku",
     "size_paths": [os.path.realpath(shutil.which("claude") or "")], "route": "Anthropic API"},
]

def hyperfine(cmd, runs, warmup):
    shell = ["--shell", "sh"] if "'" in cmd else ["-N"]
    with tempfile.TemporaryDirectory() as export_dir:
        out = os.path.join(export_dir, "results.json")
        subprocess.run(["hyperfine", *shell,
                        "--warmup", str(warmup), "--runs", str(runs), "--export-json", out, "--style", "none", cmd],
                       cwd=CWD, check=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
        with open(out) as export:
            s = json.load(export)["results"][0]["summary"]["time_wall_clock"]
    return {k: s[k] for k in ("mean", "median", "stddev", "min", "max")} | {"runs": s["count"]}

def peak_rss_mb(cmd, n=3):
    best = 0
    for _ in range(n):
        p = subprocess.run(["/usr/bin/time", "-l", "sh", "-c", cmd], cwd=CWD, stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        m = re.search(r"(\d+)\s+maximum resident set size", p.stderr)
        if m: best = max(best, int(m.group(1)))
    return round(best / 1048576, 1)

def size_mb(paths):
    total = 0
    for p in paths:
        if os.path.isfile(p): total += os.path.getsize(p)
        else:
            for d, _, fs in os.walk(p):
                for f in fs:
                    fp = os.path.join(d, f)
                    if not os.path.islink(fp): total += os.path.getsize(fp)
    return round(total / 1e6, 1)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--turn-runs", type=int, default=5)
    ap.add_argument("--out", default=os.path.join(ROOT, "bench", "results.json"))
    a = ap.parse_args()
    res = {"prompt": PROMPT, "model": "Claude Haiku 4.5", "machine": subprocess.run(["sysctl", "-n", "machdep.cpu.brand_string"], capture_output=True, text=True).stdout.strip(), "agents": []}
    for ag in AGENTS:
        v = subprocess.run(ag["version"], capture_output=True, text=True).stdout.strip().splitlines()[0]
        vcmd = " ".join(ag["version"])
        print(f"== {ag['name']} ({v})", file=sys.stderr)
        r = {"name": ag["name"], "version": v, "route": ag["route"]}
        r["startup"] = hyperfine(vcmd, 30, 3)
        r["startup_rss_mb"] = peak_rss_mb(vcmd)
        r["turn"] = hyperfine(ag["turn"], a.turn_runs, 1)
        r["turn_rss_mb"] = peak_rss_mb(ag["turn"])
        r["size_mb"] = size_mb(ag["size_paths"])
        if "size_note" in ag: r["size_note"] = ag["size_note"]
        print(f"   startup {r['startup']['median']*1000:.1f} ms  rss {r['startup_rss_mb']} MB  turn {r['turn']['median']:.2f} s  turn rss {r['turn_rss_mb']} MB  size {r['size_mb']} MB", file=sys.stderr)
        res["agents"].append(r)
    json.dump(res, open(a.out, "w"), indent=2)
    print(a.out)

if __name__ == "__main__":
    main()
