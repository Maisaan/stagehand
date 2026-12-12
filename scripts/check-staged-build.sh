#!/bin/bash
# Build only the index, so a missing file or an unstaged companion edit cannot
# make a broken commit look green. Leave the working tree and index untouched.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
snapshot="$(mktemp -d "${TMPDIR:-/tmp}/stagehand-index.XXXXXXXX")"
trap 'rm -rf "$snapshot"' EXIT
git checkout-index --all --prefix="$snapshot/"
swift build --package-path "$snapshot" --build-tests
