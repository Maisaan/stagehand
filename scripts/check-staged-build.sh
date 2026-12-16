#!/bin/bash
set -euo pipefail
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'USAGE'
Usage: scripts/check-staged-build.sh

Builds the app and tests from exactly the files in the Git index, in a temporary copy,
so a missing file or an unstaged companion edit cannot make a commit look green.
Leaves the working tree and the index untouched.
USAGE
    exit 0
fi
cd "$(git rev-parse --show-toplevel)"
snapshot="$(mktemp -d "${TMPDIR:-/tmp}/stagehand-index.XXXXXXXX")"
trap 'rm -rf "$snapshot"' EXIT
git checkout-index --all --prefix="$snapshot/"
swift build --package-path "$snapshot" --build-tests
