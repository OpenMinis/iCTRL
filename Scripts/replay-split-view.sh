#!/bin/sh
# Split-view window resolution, replayed offline on a device screenshot (and
# optionally the target app's raw page_source), with the runner's own code.
#   Scripts/replay-split-view.sh <screenshot> [page_source.txt] [app_w app_h]
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/ictrl-replay.XXXXXX")
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
swiftc -O -module-cache-path "$tmp/module-cache" \
    "$root/iCTRLUITests/AppViewport.swift" \
    "$root/Tests/AppViewportReplay/main.swift" \
    -o "$tmp/replay"
"$tmp/replay" "$@"
