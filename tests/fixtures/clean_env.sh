# Source this first in every shell test (scripts/test.sh does too): settings of the calling shell must not reach a test.
# - JGOOSE_*: a jgoose that runs the tests exports its own state, such as JGOOSE_UNTRUSTED. JGOOSE_BIN stays: it names
#   the binary to test.
# - XDG_CONFIG_HOME, GIT_CONFIG_GLOBAL: with them set, `git config --global` under a fake HOME writes to the real
#   config of the user.
# Plain sh: installer_test.sh is not a bash script.
for _v in $(env | sed -nE 's/^(JGOOSE_[A-Za-z0-9_]*|GIT_CONFIG[A-Za-z0-9_]*|XDG_(CONFIG|CACHE|DATA|STATE)_HOME)=.*/\1/p'); do
    [ "$_v" = JGOOSE_BIN ] || unset "$_v"
done
unset _v

# in_temp DIR: is DIR in a temp folder, which the sandbox leaves writable by design?
in_temp() {
    _p=$(cd "$1" 2>/dev/null && pwd -P) || return 1
    for _d in /tmp "${TMPDIR:-/tmp}" /private/var/folders; do
        _d=$(cd "$_d" 2>/dev/null && pwd -P) || continue
        case "$_p/" in "$_d"/*) return 0 ;; esac
    done
    return 1
}

# check_outside DIR STATUS NAME [OUTPUT]: the test's own check, for a write to DIR that the sandbox must block.
# Skipped when DIR is in a temp folder: it is not outside then.
check_outside() {
    _dir=$1; shift
    if in_temp "$_dir"; then echo "ok   skip: $2 ($_dir is in a temp folder, which the sandbox leaves writable)"; else check "$@"; fi
}
