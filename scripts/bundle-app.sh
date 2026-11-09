#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-release}"
case "$configuration" in
  debug|release) ;;
  *) echo "Usage: $0 [debug|release]" >&2; exit 2 ;;
esac
scripts/build-core.sh
scripts/swiftw build -c "$configuration" --package-path app
bin_dir="$(scripts/swiftw build -c "$configuration" --package-path app --show-bin-path)"
mkdir -p build/PaneCord.app/Contents/{MacOS,Resources}
cat > build/PaneCord.app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.panecord.PaneCord</string>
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
cp "$bin_dir/PaneCord" build/PaneCord.app/Contents/MacOS/PaneCord
codesign --force -s - build/PaneCord.app
