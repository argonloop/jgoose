#!/usr/bin/env bash
# Verify that launchers use a held fixture port and fail closed if the worker dies.
set -eu
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
work=$(mktemp -d)
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'stop_fake_provider; rm -rf "$work"' EXIT

if FAKE_TLS_CERT="$work/missing.pem" start_fake_provider "$work/bad.log" 2>"$work/start.err"; then
    echo "FAIL fixture with invalid configuration reported readiness"
    exit 1
fi
stop_fake_provider

start_fake_provider "$work/requests.log"
curl -fsS --max-time 2 "http://127.0.0.1:$port/page?ready" | grep -qx 'PAGE /page?ready'
kill -TERM "$(pgrep -P "$srv")"
for ((attempt=0; attempt<50; attempt++)); do
    [ ! -e "$work/requests.log.port" ] && break
    sleep 0.1
done
[ ! -e "$work/requests.log.port" ]
python3 - "$port" <<'PY'
import errno, socket, sys

with socket.socket() as sock:
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        sock.bind(("127.0.0.1", int(sys.argv[1])))
    except OSError as exc:
        if exc.errno != errno.EADDRINUSE:
            raise
    else:
        sys.exit("FAIL fixture released its port before launcher cleanup")
PY
echo "ok   fixture startup fails closed and a stopped worker's port stays reserved"
