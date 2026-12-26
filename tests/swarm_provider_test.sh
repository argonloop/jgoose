#!/usr/bin/env bash
# Run the benchmark with its authenticated fixture, then check that a failed launch aborts it.
set -eu
. "$(dirname "$0")/fixtures/clean_env.sh"

out=$(bash bench/swarm.sh 1 1 2>&1) || { printf '%s\n' "$out"; exit 1; }
[[ "$out" == *"tasks=1 ok=1 err=0"* ]] || { printf '%s\n' "$out"; exit 1; }
echo "ok   swarm completes against its authenticated fixture"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat >"$work/python3" <<'EOF'
#!/bin/sh
exit 42
EOF
chmod +x "$work/python3"
if out=$(PATH="$work:$PATH" bash bench/swarm.sh 1 1 2>&1); then
    printf 'FAIL benchmark succeeded after the provider failed to start\n%s\n' "$out"
    exit 1
fi
if [[ "$out" != *"Swarm fixture provider exited"* || "$out" == *"tasks="* ]]; then
    printf 'FAIL benchmark did not stop at provider startup\n%s\n' "$out"
    exit 1
fi
echo "ok   swarm aborts before starting children when the fixture exits"
