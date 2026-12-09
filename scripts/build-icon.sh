#!/bin/bash
# Usage: scripts/build-icon.sh
# Regenerates app/Icon/AppIcon.icns from app/Icon/PaneCord.icon with Apple's
# Icon Composer renderer (ictool). Needs Icon Composer in /Applications
# (`brew install --cask icon-composer`). The .icns is the fallback icon for
# builds without Xcode's actool; run this after editing the .icon document.
set -euo pipefail
cd "$(dirname "$0")/.."
ictool="${ICTOOL:-/Applications/Icon Composer.app/Contents/Executables/ictool}"
[[ -x "$ictool" ]] || { echo "ictool not found: $ictool" >&2; exit 1; }
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
iconset="$work/AppIcon.iconset"
mkdir -p "$iconset"
# macOS icon grid: the artwork is 824/1024 of the canvas, centered.
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    px=$((size * scale))
    art=$((px * 824 / 1024))
    name="icon_${size}x${size}"
    [[ $scale == 2 ]] && name="${name}@2x"
    "$ictool" app/Icon/PaneCord.icon --export-image --output-file "$work/art.png" \
      --platform macOS --rendition Default --width "$art" --height "$art" --scale 1 >/dev/null
    sips --padToHeightWidth "$px" "$px" "$work/art.png" --out "$iconset/$name.png" >/dev/null
  done
done
iconutil -c icns "$iconset" -o app/Icon/AppIcon.icns
cp app/Icon/AppIcon.icns app/Sources/PaneCordKit/Resources/AppIcon.icns
echo "Wrote app/Icon/AppIcon.icns"
