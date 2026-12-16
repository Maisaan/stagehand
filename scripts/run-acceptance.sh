#!/bin/bash
set -euo pipefail
# Runs the short focus and navigation acceptance check against disposable windows.
# Quit the normal Stagehand first. Do not type or click until it prints a result:
# any real input makes the verdict INVALID. Exits 0 only when the report starts with PASS. STAGEHAND_APP selects the build;
# it defaults to dist/Stagehand.app when present, otherwise /Applications.
# STAGEHAND_ACCEPTANCE_TIMEOUT caps the run in seconds (default 180, 300 with the hang stage).
# ACCEPTANCE_SYSTEM=1 adds the system stage: a display scaling change and a native
# Desktop switch (see docs/ACCEPTANCE.md). The screen flickers during it.
# ACCEPTANCE_HANG=1 adds the hang stage: a third probe app stops answering while the
# others are navigated, then answers again (see docs/ACCEPTANCE.md).
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -n "${STAGEHAND_APP:-}" ]]; then
    app="$STAGEHAND_APP"
elif [[ -d "$root/dist/Stagehand.app" ]]; then
    app="$root/dist/Stagehand.app"
else
    app="/Applications/Stagehand.app"
fi
timeout_seconds="${STAGEHAND_ACCEPTANCE_TIMEOUT:-$([[ "${ACCEPTANCE_HANG:-}" == 1 ]] && echo 300 || echo 180)}"
if [[ ! -d "$app" ]]; then
    echo "Stagehand build not found at $app. Set STAGEHAND_APP or run scripts/build-app.sh." >&2
    exit 1
fi
if pgrep -f "Stagehand.app/Contents/MacOS/Stagehand" >/dev/null; then
    echo "Quit Stagehand first so only one controller manages windows." >&2
    exit 1
fi
probe_binary="$root/dist/AcceptanceProbe.app/Contents/MacOS/AcceptanceProbe"
if [[ ! -x "$probe_binary" || "$root/scripts/probes/AcceptanceProbe.swift" -nt "$probe_binary" ]]; then
    "$root/scripts/build-probe.sh" Acceptance >/dev/null
fi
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
# Launch through LaunchServices: running the binary from a shell would make
# macOS check the terminal's Accessibility permission instead of Stagehand's.
# `open -W` has no timeout of its own, so run it in the background and watch it.
open -W -n "$app" --args --acceptance "$root/dist/AcceptanceProbe.app" --acceptance-output "$report" \
    ${stage_arguments[@]+"${stage_arguments[@]}"} &
open_pid=$!
deadline=$((SECONDS + timeout_seconds))
while kill -0 "$open_pid" 2>/dev/null; do
    if (( SECONDS >= deadline )); then
        echo "FAIL: the acceptance run did not finish within ${timeout_seconds}s; stopping Stagehand." >&2
        pkill -f "$app/Contents/MacOS/Stagehand" 2>/dev/null || true
        pkill -f "AcceptanceProbe.app/Contents/MacOS/AcceptanceProbe" 2>/dev/null || true
        sleep 1
        kill "$open_pid" 2>/dev/null || true
        [[ -s "$report" ]] && cat "$report"
        exit 1
    fi
    sleep 1
done
wait "$open_pid" || true
if [[ ! -s "$report" ]]; then
    echo "FAIL: Stagehand wrote no acceptance report. Check Accessibility permission and ~/Library/Logs/Stagehand/stagehand.log." >&2
    exit 1
fi
cat "$report"
# The first line of the report is the verdict: "PASS", "FAIL", or "INVALID (owner input)".
if head -n 1 "$report" | grep -q '^PASS'; then
    exit 0
fi
exit 1
