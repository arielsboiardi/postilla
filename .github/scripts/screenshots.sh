#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Opens a Debug build of the Mac app on a test PDF in several states and captures its
# window, title bar included, so CI can show how the interface looks on each version of
# macOS it runs (uploaded as an artifact). The states come from the app's Debug-only
# launch arguments (ScreenshotSetup in DocumentView.swift).
#
#   .github/scripts/screenshots.sh <Postilla.app> <output folder> <file.pdf>
set -euo pipefail

app=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
out=$2
pdf=$3
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$out"
tools=$(mktemp -d)
swiftc -O "$here/window-id.swift" -o "$tools/window-id"

# name, mode, window width
states=(
    "reading read 1200"
    "annotate annotate 1200"
    "fill-and-sign sign 1200"
    "annotate-800 annotate 800"
    "fill-and-sign-560 sign 560"
)
for state in "${states[@]}"; do
    read -r name mode width <<<"$state"
    open -n -a "$app" "$pdf" --args -ApplePersistenceIgnoreState YES \
        -ScreenshotMode "$mode" -ScreenshotWidth "$width"
    sleep 6
    pid=$(pgrep -n -f "$app/Contents/MacOS/")
    if id=$("$tools/window-id" "$pid"); then
        screencapture -x -o -l"$id" "$out/$name.png" || echo "Couldn't capture $name"
    else
        echo "No window for $name"
    fi
    kill "$pid"
    sleep 1
done
rm -rf "$tools"
ls -l "$out"
