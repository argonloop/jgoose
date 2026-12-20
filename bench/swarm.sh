#!/usr/bin/env bash
# Swarm benchmark: one subagent tool call with N tasks (default 50) against the offline fake provider.
# Each child runs a bash tool call (sleep 1; exit 0) and then answers. Reports wall time and peak total RSS of
# all jgoose processes (parent harness + children), sampled every 100 ms with ps.
# usage: bench/swarm.sh [n_tasks] [max_parallel]     (run from the repo root after `goose build jgoose.goose`)
set -u
cd "$(dirname "$0")/.."
n=${1:-50}; par=${2:-12}
goose build tests/swarm_bench.goose >/dev/null || exit 1
work=$(mktemp -d); port=$((20000 + RANDOM % 20000))
python3 tests/fixtures/fake_provider.py "$port" "$work/req.log" & srv=$!
trap 'kill $srv 2>/dev/null; rm -rf "$work"' EXIT
for _ in $(seq 50); do (echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null && break; sleep 0.1; done
export JGOOSE_HOME="$work/home" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model JGOOSE_MAX_PARALLEL=$par
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
mkdir -p "$work/proj" "$JGOOSE_HOME"
./tests/swarm_bench "$PWD/jgoose" "$work/proj" "$n" "BASHCMD: sleep 1; exit 0" & app=$!
# sample the harness and its descendants that are jgoose processes (not other jgoose sessions on the machine)
peak=0; peakn=0
while kill -0 $app 2>/dev/null; do
    s=$(ps -A -o pid=,ppid=,rss=,comm= | awk -v root=$app '
        { pp[$1] = $2; rss[$1] = $3; cm[$1] = $4 }
        END { for (p in pp) { q = p; while (q != "" && q != root && q > 1) q = pp[q];
                  if (q == root && cm[p] ~ /(jgoose|swarm_bench)$/) { t += rss[p]; c++ } }
              print t+0, c+0 }')
    t=${s% *}; c=${s#* }
    [ "$t" -gt "$peak" ] && peak=$t; [ "$c" -gt "$peakn" ] && peakn=$c
    sleep 0.1
done
wait $app
echo "peak_rss_total_mb=$((peak / 1024)) peak_processes=$peakn max_parallel=$par"
