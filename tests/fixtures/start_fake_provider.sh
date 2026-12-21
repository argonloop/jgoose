# Source from a launcher with $root set and a private mktemp directory for the log.
# Install the caller's cleanup trap before starting the server.
srv=
fake_provider_ready() {
    kill -0 "$srv" 2>/dev/null && [ -s "$1.port" ]
}
start_fake_provider() {
    local log=$1 attempt
    python3 "$root/tests/fixtures/fake_provider.py" 0 "$log" "$log.port" &
    srv=$!
    for ((attempt=0; attempt<50; attempt++)); do
        kill -0 "$srv" 2>/dev/null || break
        if fake_provider_ready "$log" && IFS= read -r port < "$log.port"; then
            case "$port" in
                ''|0*|*[!0-9]*|??????*) echo "Invalid fake provider port" >&2; return 1 ;;
            esac
            [ "$port" -le 65535 ] || { echo "Fake provider port out of range" >&2; return 1; }
            # Keep the local client connection direct even with inherited proxy settings.
            local exclusions=${no_proxy:-${NO_PROXY:-}}
            export no_proxy="127.0.0.1,localhost${exclusions:+,$exclusions}"
            export NO_PROXY="$no_proxy"
            return 0
        fi
        sleep 0.1
    done
    echo "Fake provider failed to start" >&2
    return 1
}
stop_fake_provider() {
    if [ -n "$srv" ]; then
        kill "$srv" 2>/dev/null || :
        wait "$srv" 2>/dev/null || :
    fi
}
