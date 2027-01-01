#!/usr/bin/env bash
# Post-quantum TLS policy (JGOOSE_PQ_TLS) end to end: the real ./jgoose against
# tests/fixtures/fake_provider.py served over TLS on loopback with a throwaway CA.
#   - an ML-KEM server is reached and the negotiated group is X25519MLKEM768
#   - a classical-only server is refused under require (default), allowed under prefer
#   - plain http:// to a remote host is refused before any connection
# Skips the TLS cases when this build's libcurl or python's ssl lacks ML-KEM.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(mktemp -d)
source "$root/tests/fixtures/start_fake_provider.sh"
pids=()
trap 'for srv in "${pids[@]}"; do stop_fake_provider; done; rm -rf "$work"' EXIT

fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }

export JGOOSE_HOME="$work/home" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_MODEL=fake-model
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY JGOOSE_PQ_TLS
mkdir -p "$JGOOSE_HOME" "$work/proj"
cd "$work/proj"   # the data directory lies beside the project, never in it

# Policy checks that need no TLS stack and no network.
info=$("$bin" --tls-info); check $? "--tls-info exits 0"
has "$info" "JGOOSE_PQ_TLS=require"; check $? "require is the default" "$info"
has "$(JGOOSE_PQ_TLS=bogus "$bin" --tls-info)" "JGOOSE_PQ_TLS=require"; check $? "unknown JGOOSE_PQ_TLS value falls back to require"
has "$(JGOOSE_PQ_TLS=off "$bin" --tls-info)" "JGOOSE_PQ_TLS=off"; check $? "JGOOSE_PQ_TLS=off is reported"
out=$(JGOOSE_BASE_URL="http://example.invalid/v1" "$bin" -p hi 2>&1); rc=$?
[ $rc != 0 ] && has "$out" "refusing unencrypted request"; check $? "require refuses plain http to a remote host" "$out"
out=$(JGOOSE_PQ_TLS=off JGOOSE_BASE_URL="http://example.invalid/v1" "$bin" -p hi 2>&1)
has "$out" "refusing unencrypted" && r=1 || r=0; check $r "off does not refuse plain http" "$out"

if has "$info" "UNAVAILABLE"; then
    out=$(JGOOSE_BASE_URL="https://127.0.0.1:1/v1" "$bin" -p hi 2>&1); rc=$?
    [ $rc != 0 ] && has "$out" "has no ML-KEM key exchange"; check $? "require refuses https when the TLS library lacks ML-KEM" "$out"
    echo "skip TLS handshake cases: this build's libcurl has no ML-KEM ($(echo "$info" | head -1))"
    exit $((fails > 0))
fi
if ! python3 -c 'import ssl,sys; sys.exit(0 if hasattr(ssl.SSLContext,"set_groups") and "X25519MLKEM768" in ssl.create_default_context().get_groups() else 1)' 2>/dev/null; then
    echo "skip TLS handshake cases: python3 ssl lacks ML-KEM groups"
    exit $((fails > 0))
fi

# Throwaway CA + localhost certificate (python cryptography is not assumed; use openssl).
osl=openssl
for c in /opt/homebrew/opt/openssl@3/bin/openssl /usr/local/opt/openssl@3/bin/openssl; do [ -x "$c" ] && osl=$c && break; done
"$osl" req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 -subj /CN=jgoose-test-ca \
    -keyout ca.key -out ca.pem >/dev/null 2>&1
"$osl" req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj /CN=localhost -keyout srv.key -out srv.csr >/dev/null 2>&1
printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\n' > ext.cnf
"$osl" x509 -req -in srv.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 1 -extfile ext.cnf -out srv.pem >/dev/null 2>&1
[ -s srv.pem ]; check $? "test certificate created"
export SSL_CERT_FILE="$PWD/ca.pem"

serve() {  # serve <groups or ""> -> sets port
    FAKE_TLS_CERT=srv.pem FAKE_TLS_KEY=srv.key FAKE_TLS_GROUPS="$1" \
        start_fake_provider "$2" || { pids+=("$srv"); return 1; }
    pids+=("$srv")
}

serve "" "$work/req-pq.log" || exit 1   # server defaults: ML-KEM offered alongside classical groups
pq=$port
out=$(JGOOSE_BASE_URL="https://127.0.0.1:$pq/v1" "$bin" -p "quantum safe" 2>&1); rc=$?
[ $rc = 0 ] && [ "$out" = "pong: quantum safe" ]; check $? "require: turn over TLS to an ML-KEM server" "$out"
grp=$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["tls_group"])' "$work/req-pq.log" 2>&1)
[ "$grp" = "X25519MLKEM768" ]; check $? "negotiated key exchange is X25519MLKEM768" "$grp"

serve "X25519:secp256r1" "$work/req-cl.log" || exit 1   # classical-only server
cl=$port
out=$(JGOOSE_BASE_URL="https://127.0.0.1:$cl/v1" "$bin" -p "downgrade me" 2>&1); rc=$?
[ $rc != 0 ] && has "$out" "post-quantum TLS is required"; check $? "require: classical-only server is refused with a hint" "$out"
has "$out" "retrying" && r=1 || r=0; check $r "require: a policy refusal is not retried" "$out"
[ ! -s "$work/req-cl.log" ]; check $? "require: no request reached the classical server"
out=$(JGOOSE_PQ_TLS=prefer JGOOSE_BASE_URL="https://127.0.0.1:$cl/v1" "$bin" -p "classical ok" 2>&1); rc=$?
[ $rc = 0 ] && [ "$out" = "pong: classical ok" ]; check $? "prefer: classical-only server is allowed" "$out"
out=$(JGOOSE_PQ_TLS=prefer JGOOSE_BASE_URL="https://127.0.0.1:$pq/v1" "$bin" -p "still pq" 2>&1)
grp=$(tail -1 "$work/req-pq.log" | python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["tls_group"])' 2>&1)
[ "$grp" = "X25519MLKEM768" ]; check $? "prefer: ML-KEM is chosen when the server has it" "$grp"

unset SSL_CERT_FILE
out=$(JGOOSE_BASE_URL="https://127.0.0.1:$pq/v1" "$bin" -p "untrusted" 2>&1); rc=$?
[ $rc != 0 ]; check $? "certificate is still verified (untrusted CA refused)" "$out"

exit $((fails > 0))
