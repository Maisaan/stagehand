#!/bin/bash
set -euo pipefail
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'USAGE'
Usage: scripts/find-dead-code.sh

Lists code nothing uses, with Periphery (brew install periphery). Prints two scans:
counting the tests as users, then without them (code that only tests use).
Builds into its own scratch directory, so the normal .build is left alone; about 30 s.

Environment:
  STAGEHAND_PERIPHERY_SCRATCH  scratch directory (default .build/periphery)
USAGE
    exit 0
fi
cd "$(dirname "$0")/.."
scratch="${STAGEHAND_PERIPHERY_SCRATCH:-.build/periphery}"
mkdir -p "$scratch"
command -v periphery >/dev/null || { echo "Install Periphery: brew install periphery" >&2; exit 1; }
swift build --build-tests --scratch-path "$scratch" \
    -Xswiftc -index-store-path -Xswiftc "$scratch/out" >"$scratch/build.log" 2>&1 \
    || { echo "Build failed; see $scratch/build.log" >&2; exit 1; }
scan() {
    periphery scan --skip-build --index-store-path "$scratch/out" \
        --retain-codable-properties --retain-assign-only-properties --quiet "$@" \
        | checkout_prefix="$PWD/" awk 'index($0, ENVIRON["checkout_prefix"]) == 1 { $0 = substr($0, length(ENVIRON["checkout_prefix"]) + 1) } { print }'
}
echo "== unused, tests counted as users"
scan
echo "== unused outside tests"
scan --exclude-tests --exclude-targets StagehandTestSupport
