#!/bin/bash
# Compile locally: do not ship a machine-specific executable or invoke a
# Developer Tools installation prompt on a managed Mac.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source_file="$ROOT/scripts/session_display_sampler.swift"
target="$ROOT/cache/session-display-sampler"
if [[ ! -x "$target" || "$source_file" -nt "$target" ]]; then
    if ! /usr/bin/xcode-select -p >/dev/null 2>&1 || ! /usr/bin/xcrun --find swiftc >/dev/null 2>&1; then
        echo "Display sampler not installed: Swift command-line tools unavailable; using paced display fallback." >&2
        exit 1
    fi
    mkdir -p "$ROOT/cache"
    temp=$(mktemp "$target.XXXXXX")
    trap 'rm -f "$temp"' EXIT
    /usr/bin/xcrun swiftc -O "$source_file" -o "$temp"
    chmod 755 "$temp"
    mv -f "$temp" "$target"
fi
if [[ "${1:-}" == "--reload-agent" ]]; then
    job="gui/$(id -u)/com.nagbot.computer-activity"
    if launchctl print "$job" >/dev/null 2>&1; then
        launchctl kickstart -k "$job"
    fi
fi
