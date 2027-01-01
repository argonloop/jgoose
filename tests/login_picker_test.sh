#!/usr/bin/env bash
# Bare /login offers the providers, then continues into the chosen one. No network, no credentials.
set -eu
. "$(dirname "$0")/fixtures/clean_env.sh"
bin=$PWD/jgoose
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME=$work JGOOSE_HOME=$work/jgoose
unset JGOOSE_PROVIDER JGOOSE_MODEL JGOOSE_BASE_URL JGOOSE_OAUTH_CLIENT_ID JGOOSE_AZURE_CLIENT_ID
mkdir "$work/proj"; cd "$work/proj"   # the data directory lies beside the project, never in it
# The picker lists every provider.
printf '/login\n\n/quit\n' | "$bin" --plain >log 2>&1
grep -q 'Sign in with' log
grep -q '1) Claude subscription' log
grep -q '2) Azure OpenAI' log
grep -q '3) Custom OAuth' log
grep -q 'Login cancelled' log
# Choosing an entry continues into that provider's sign-in (unconfigured here, so it says what is missing).
printf '/login\n2\n/quit\n' | "$bin" --plain >log 2>&1
grep -q 'Configure JGOOSE_AZURE_' log
printf '/login\n3\n/quit\n' | "$bin" --plain >log 2>&1
grep -q 'Configure JGOOSE_OAUTH_' log
# /login <provider> still skips the picker.
printf '/login oauth\n/quit\n' | "$bin" --plain >log 2>&1
if grep -q 'Sign in with' log; then exit 1; fi
grep -q 'Configure JGOOSE_OAUTH_' log
echo 'ALL PASS'
