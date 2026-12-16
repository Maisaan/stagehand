stagehand_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
acceptance_probe_bundle="$stagehand_root/dist/AcceptanceProbe.app"
acceptance_probe_executable="$acceptance_probe_bundle/Contents/MacOS/AcceptanceProbe"

extended_regex_literal() {
    printf '%s' "$1" | sed -E 's/[][\\.*^$+?(){}|]/\\&/g'
}

processes_matching() {
    pgrep -f "$(extended_regex_literal "$1")"
}

stop_processes_matching() {
    pkill -f "$(extended_regex_literal "$1")" 2>/dev/null || true
}

require_app_bundle() {
    if [[ ! -d "$1" ]]; then
        echo "Stagehand build not found at $1. Set STAGEHAND_APP or run scripts/build-app.sh." >&2
        exit 1
    fi
}

require_stagehand_not_running() {
    if processes_matching "Stagehand.app/Contents/MacOS/Stagehand" >/dev/null; then
        echo "Quit Stagehand first so only one controller manages windows." >&2
        exit 1
    fi
}

build_acceptance_probe() {
    "$stagehand_root/scripts/build-probe.sh" Acceptance >/dev/null
}

build_acceptance_probe_if_stale() {
    if [[ ! -x "$acceptance_probe_executable" ||
        "$stagehand_root/scripts/probes/AcceptanceProbe.swift" -nt "$acceptance_probe_executable" ]]; then
        build_acceptance_probe
    fi
}

launch_through_launch_services() {
    local app="$1"
    shift
    /usr/bin/open -W -n "$app" --args "$@" &
}

wait_for_exit_or_deadline() {
    local pid="$1" deadline=$((SECONDS + $2))
    while kill -0 "$pid" 2>/dev/null; do
        if ((SECONDS >= deadline)); then
            return 1
        fi
        sleep 1
    done
}
