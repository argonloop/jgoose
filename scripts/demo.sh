#!/usr/bin/env bash
# Records docs/demo.gif offline: fake provider (tests/fixtures/fake_provider.py) + vhs docs/demo.tape.
set -eu
cd "$(dirname "$0")/.."
root=$(pwd)
[ -x ./jgoose ] || goose build jgoose.goose
work=$(cd "$(mktemp -d)" && pwd -P)   # physical path, so HOME matches the cwd jgoose sees
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'stop_fake_provider; rm -rf "$work"' EXIT
start_fake_provider "$work/requests.log"
mkdir -p "$work/bin" "$work/proj" "$work/home"
ln -s "$root/jgoose" "$work/bin/jgoose"
# HOME=$work makes the banner show "~/my-app"; "openrouter.ai" in the fake URL path keeps the provider label realistic
mkdir -p "$work/my-app"
HOME="$work" PATH="$work/bin:$PATH" DEMO_DIR="$work/my-app" JGOOSE_HOME="$work/home" JGOOSE_PROVIDER=openrouter OPENROUTER_API_KEY=demo \
    JGOOSE_BASE_URL="http://127.0.0.1:$port/openrouter.ai/api/v1" JGOOSE_MODEL=anthropic/claude-haiku-4.5 vhs docs/demo.tape
fake_provider_ready "$work/requests.log" || { echo "Fake provider stopped during recording" >&2; exit 1; }
