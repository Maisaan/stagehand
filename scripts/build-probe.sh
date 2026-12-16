#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
probe="${1:-}"
case "$probe" in
    Acceptance | Discovery) ;;
    *)
        echo "Usage: scripts/build-probe.sh Acceptance|Discovery" >&2
        exit 2
        ;;
esac
name="${probe}Probe"
bundle="$root/dist/$name.app"
mkdir -p "$bundle/Contents/MacOS"
swiftc -O -o "$bundle/Contents/MacOS/$name" "$root/scripts/probes/$name.swift"
install -m 644 "$root/scripts/probes/$name-Info.plist" "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"
printf 'Built %s\n' "$bundle"
