#!/usr/bin/env bash
# Swarm benchmark: one subagent tool call with N tasks (default 50) against the offline fake provider.
# Each child runs a bash tool call (sleep 1; exit 0) and then answers. Reports wall time and peak total RSS of
# all jgoose processes (parent harness + children), sampled every 100 ms with ps.
# usage: bench/swarm.sh [n_tasks] [max_parallel]     (run from the repo root after `goose build jgoose.goose`)
set -u
cd "$(dirname "$0")/.."
n=${1:-50}; par=${2:-12}
goose build tests/swarm_bench.goose >/dev/null || exit 1
work=$(mktemp -d) || exit 1
srv= app=
cleanup() {
    if [ -n "$app" ]; then kill "$app" 2>/dev/null; wait "$app" 2>/dev/null; fi
    if [ -n "$srv" ]; then kill "$srv" 2>/dev/null; wait "$srv" 2>/dev/null; fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Authenticate the fixture on every request, even if another process takes its port after it exits.
cat >"$work/tls.cnf" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = identity
[dn]
CN = jgoose swarm fixture
[identity]
subjectAltName = IP:127.0.0.1
EOF
(umask 077; openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 \
    -subj '/CN=jgoose swarm fixture' -config "$work/tls.cnf" -keyout "$work/key.pem" -out "$work/cert.pem") || exit 1
FAKE_TLS_CERT="$work/cert.pem" FAKE_TLS_KEY="$work/key.pem" FAKE_TLS_GROUPS= FAKE_PROVIDER_READY_FILE="$work/port" \
    python3 tests/fixtures/fake_provider.py 0 "$work/req.log" & srv=$!
provider_failed() { echo "Swarm fixture provider $1" >&2; exit 1; }
port=
# Allow up to 20s for cold Python/TLS startup on hosted runners.
for ((attempt = 0; attempt < 200; attempt++)); do
    kill -0 "$srv" 2>/dev/null || provider_failed "exited"
    if [ -f "$work/port" ] && read -r port <"$work/port"; then break; fi
    sleep 0.1
done
case "$port" in
    '') provider_failed "did not publish a port" ;;
    0*|*[!0-9]*|??????*) provider_failed "published an invalid port" ;;
esac
[ "$port" -le 65535 ] || provider_failed "published an out-of-range port"
kill -0 "$srv" 2>/dev/null || provider_failed "exited"

export SSL_CERT_FILE="$work/cert.pem" no_proxy=127.0.0.1 NO_PROXY=127.0.0.1
# The offline fixture also runs with Python TLS libraries that lack ML-KEM.
export JGOOSE_PQ_TLS=prefer
export JGOOSE_HOME="$work/home" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="https://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model JGOOSE_MAX_PARALLEL=$par
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
mkdir -p "$work/proj" "$JGOOSE_HOME" || exit 1
./tests/swarm_bench "$PWD/jgoose" "$work/proj" "$n" "BASHCMD: sleep 1; exit 0" & app=$!
# sample the harness and its descendants that are jgoose processes (not other jgoose sessions on the machine)
peak=0; peakn=0
while kill -0 $app 2>/dev/null; do
    kill -0 "$srv" 2>/dev/null || provider_failed "exited"
    s=$(ps -A -o pid=,ppid=,rss=,comm= | awk -v root=$app '
        { pp[$1] = $2; rss[$1] = $3; cm[$1] = $4 }
        END { for (p in pp) { q = p; while (q != "" && q != root && q > 1) q = pp[q];
                  if (q == root && cm[p] ~ /(jgoose|swarm_bench)$/) { t += rss[p]; c++ } }
              print t+0, c+0 }')
    t=${s% *}; c=${s#* }
    [ "$t" -gt "$peak" ] && peak=$t; [ "$c" -gt "$peakn" ] && peakn=$c
    sleep 0.1
done
wait "$app"
status=$?
app=
kill -0 "$srv" 2>/dev/null || provider_failed "exited"
[ "$status" -eq 0 ] || exit "$status"
echo "peak_rss_total_mb=$((peak / 1024)) peak_processes=$peakn max_parallel=$par"
