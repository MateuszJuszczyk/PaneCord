#!/bin/bash
# Usage: scripts/bundle-app.sh [debug|release] [output-dir]
# Writes <output-dir>/PaneCord.app (default: build/PaneCord.app).
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-release}"
out_dir="${2:-build}"
case "$configuration" in
  debug|release) ;;
  *) echo "Usage: $0 [debug|release] [output-dir]" >&2; exit 2 ;;
esac
bundle_id="app.panecord.PaneCord"
scripts/build-core.sh
scripts/swiftw build -c "$configuration" --package-path app
bin_dir="$(scripts/swiftw build -c "$configuration" --package-path app --show-bin-path)"
app="$out_dir/PaneCord.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle_id</string>
<key>CFBundleName</key><string>PaneCord</string>
<key>CFBundleDisplayName</key><string>PaneCord</string>
<key>CFBundleExecutable</key><string>PaneCord</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSApplicationCategoryType</key><string>public.app-category.social-networking</string>
<key>CFBundleShortVersionString</key><string>0.0.1</string>
</dict></plist>
PLIST
# Replace the executable atomically (new inode), so a running copy is never modified in place.
cp "$bin_dir/PaneCord" "$app/Contents/MacOS/.PaneCord.new"
mv -f "$app/Contents/MacOS/.PaneCord.new" "$app/Contents/MacOS/PaneCord"
# Keep codesign's default designated requirement. An identifier-only requirement
# lets unrelated ad-hoc binaries claim the same Keychain identity.
# Supply an existing certificate identity for stable identity across local builds.
signing_identity="${PANECORD_CODESIGN_IDENTITY:--}"
codesign --force --sign "$signing_identity" "$app"
codesign --verify --strict "$app"
requirements="$(codesign -d -r- "$app" 2>&1)"
printf '%s\n' "$requirements"
if printf '%s\n' "$requirements" | /usr/bin/grep -Eq '^(# )?designated => identifier "[^"]+"[[:space:]]*$'; then
  echo "Refusing identifier-only designated requirement" >&2
  exit 1
fi
