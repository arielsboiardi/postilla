#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Makes every app's icon from the SVG source:
#   icon/postilla-icon.svg        1024 × 1024, the macOS shape: the icon in 100–924, the rest
#                                 transparent
#   icon/postilla-icon-small.svg  optional, same canvas: a simpler drawing used for 64 px and
#                                 below, where the full one turns to mush
#
#   icon/export-icons.sh [output root]    (default: the repository)
#
# Writes, under the output root:
#   apple/Postilla/Workspace/Assets.xcassets/AppIcon.appiconset/mac-{16…1024}.png   macOS
#   apple/Postilla/Workspace/Assets.xcassets/AppIcon.appiconset/ios-1024.png        iOS
#   desktop/platform/windows/Postilla.ico                                           Windows
# Linux needs nothing more: the Flatpak installs mac-256.png.
#
# Needs Inkscape and ImageMagick (brew install --cask inkscape; brew install imagemagick).
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=${1:-$(cd "$here/.." && pwd)}
large=$here/postilla-icon.svg
small=$here/postilla-icon-small.svg
[ -f "$small" ] || small=$large
apple=$root/apple/Postilla/Workspace/Assets.xcassets/AppIcon.appiconset
windows=$root/desktop/platform/windows
mkdir -p "$apple" "$windows"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

png() { # svg, size, output, [inkscape options]
    inkscape "$1" --export-type=png --export-width="$2" --export-height="$2" \
        --export-filename="$3" "${@:4}" 2>/dev/null
}
source_for() { if [ "$1" -le 64 ]; then echo "$small"; else echo "$large"; fi; }

# macOS: the whole canvas, margin and all, as macOS expects
for s in 16 32 64 128 256 512 1024; do
    png "$(source_for $s)" $s "$apple/mac-$s.png"
done

# iOS: a full-bleed square without transparency; iOS rounds the corners itself. The icon's
# area (100–924) scaled up: its corner radius is close to the one iOS cuts, and the paper
# colour fills what little shows.
png "$large" 2048 "$tmp/ios.png"
magick "$tmp/ios.png" -crop 1648x1648+200+200 +repage -resize 1024x1024 \
    -background '#EBDAAE' -alpha remove -alpha off "$apple/ios-1024.png"

# Windows: one .ico holding the sizes Explorer, the taskbar and the title bar ask for
sizes=(16 24 32 48 64 128 256)
layers=()
for s in "${sizes[@]}"; do png "$(source_for $s)" $s "$tmp/win-$s.png"; layers+=("$tmp/win-$s.png"); done
magick "${layers[@]}" "$windows/Postilla.ico"

echo "Icons written under $root"
