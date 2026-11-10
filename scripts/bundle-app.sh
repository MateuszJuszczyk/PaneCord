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
# Ad-hoc signature with an explicit designated requirement based on the bundle identifier.
# The default ad-hoc requirement is the cdhash, which changes on every build, so macOS would
# ask for the Keychain password after each rebuild; with this requirement a one-time
# "Always Allow" keeps working across rebuilds.
codesign --force -s - -r="designated => identifier \"$bundle_id\"" "$app"
