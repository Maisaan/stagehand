#!/bin/bash
set -euo pipefail
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'USAGE'
Usage: scripts/run-acceptance.sh

Runs the short focus and navigation acceptance check against disposable probe windows
(see docs/ACCEPTANCE.md). Quit the normal Stagehand first, and do not type or click until
it prints a result: any real input makes the verdict INVALID.

Environment:
  STAGEHAND_APP                 build to test (default dist/Stagehand.app, else /Applications/Stagehand.app)
  STAGEHAND_ACCEPTANCE_TIMEOUT  seconds before the run is stopped (default 180, 300 with the hang stage)
  ACCEPTANCE_SYSTEM=1           adds the system stage: a display scaling change and a native Desktop
                                switch; the screen flickers
  ACCEPTANCE_HANG=1             adds the hang stage: a third probe app stops answering, then answers again

Prints the report. Exits 0 only when its first line is PASS; an empty report, FAIL, INVALID
or a timeout exits 1.
USAGE
    exit 0
fi
source "$(dirname "${BASH_SOURCE[0]}")/lib/live-run.sh"
root="$stagehand_root"
if [[ -n "${STAGEHAND_APP:-}" ]]; then
    app="$STAGEHAND_APP"
elif [[ -d "$root/dist/Stagehand.app" ]]; then
    app="$root/dist/Stagehand.app"
else
    app="/Applications/Stagehand.app"
fi
timeout_seconds="${STAGEHAND_ACCEPTANCE_TIMEOUT:-$([[ "${ACCEPTANCE_HANG:-}" == 1 ]] && echo 300 || echo 180)}"
require_app_bundle "$app"
require_stagehand_not_running
build_acceptance_probe_if_stale
report="$(mktemp -t stagehand-acceptance)"
stage_arguments=()
stage_note=""
if [[ "${ACCEPTANCE_SYSTEM:-}" == 1 ]]; then
    stage_arguments=(--acceptance-system)
    stage_note=", with the system stage: the screen will flicker"
fi
if [[ "${ACCEPTANCE_HANG:-}" == 1 ]]; then
    stage_arguments+=(--acceptance-hang)
    stage_note+=", with the hang stage"
fi
trap 'rm -f "$report"' EXIT
echo "Running acceptance with $app (timeout ${timeout_seconds}s)$stage_note"
launch_through_launch_services "$app" --acceptance "$acceptance_probe_bundle" --acceptance-output "$report" \
    ${stage_arguments[@]+"${stage_arguments[@]}"}
open_pid=$!
if ! wait_for_exit_or_deadline "$open_pid" "$timeout_seconds"; then
    echo "FAIL: the acceptance run did not finish within ${timeout_seconds}s; stopping Stagehand." >&2
    stop_processes_matching "$app/Contents/MacOS/Stagehand"
    stop_processes_matching "AcceptanceProbe.app/Contents/MacOS/AcceptanceProbe"
    sleep 1
    kill "$open_pid" 2>/dev/null || true
    [[ -s "$report" ]] && cat "$report"
    exit 1
fi
wait "$open_pid" || true
if [[ ! -s "$report" ]]; then
    echo "FAIL: Stagehand wrote no acceptance report. Check Accessibility permission and ~/Library/Logs/Stagehand/stagehand.log." >&2
    exit 1
fi
cat "$report"
if head -n 1 "$report" | grep -q '^PASS'; then
    exit 0
fi
exit 1
