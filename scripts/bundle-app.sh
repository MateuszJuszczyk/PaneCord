#!/bin/bash
# Usage: scripts/bundle-app.sh [debug|release] [output-dir]
# Writes <output-dir>/PaneCord.app (default: build/PaneCord.app).
# Environment:
#   PANECORD_VERSION          Bundle version, e.g. 0.2.0 or v0.2.0-beta.1. Default: the git tag
#                             (scripts/resolve-version.sh).
#   PANECORD_UPDATES_ENABLED  true|false: whether the app checks GitHub for newer releases.
#                             Default: false while the repository is private (GitHub answers 404
#                             to the unauthenticated check). Set true once releases are public.
#   PANECORD_CODESIGN_IDENTITY  Signing identity (default: ad-hoc).
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-release}"
out_dir="${2:-build}"
case "$configuration" in
  debug|release) ;;
  *) echo "Usage: $0 [debug|release] [output-dir]" >&2; exit 2 ;;
esac
bundle_id="app.panecord.PaneCord"
version="$(scripts/resolve-version.sh)"
updates_enabled="${PANECORD_UPDATES_ENABLED:-false}"
case "$(printf '%s' "$updates_enabled" | tr '[:upper:]' '[:lower:]')" in
  true|1|yes) updates_enabled=true ;;
  false|0|no) updates_enabled=false ;;
  *) echo "PANECORD_UPDATES_ENABLED must be true or false, not '$updates_enabled'" >&2; exit 2 ;;
esac
# Capture both ends of the build. A concurrent commit must not relabel an older
# executable as a clean build of the new HEAD.
revision="$(git rev-parse --verify HEAD)"
source_status_before="$(git status --porcelain --untracked-files=all)"
scripts/build-core.sh
scripts/swiftw build -c "$configuration" --package-path app
bin_dir="$(scripts/swiftw build -c "$configuration" --package-path app --show-bin-path)"
revision_after="$(git rev-parse --verify HEAD)"
source_status_after="$(git status --porcelain --untracked-files=all)"
if [[ -n "$source_status_before" || -n "$source_status_after" || "$revision" != "$revision_after" ]]; then
  dirty=true
else
  dirty=false
fi
app="$out_dir/PaneCord.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle_id</string>
<key>NSMicrophoneUsageDescription</key><string>PaneCord uses your microphone in calls and when you start a microphone test.</string>
<key>NSCameraUsageDescription</key><string>PaneCord uses your camera when you preview it or share video in a call.</string>
<key>CFBundleName</key><string>PaneCord</string>
<key>CFBundleURLTypes</key><array><dict>
<key>CFBundleURLName</key><string>$bundle_id</string>
<key>CFBundleURLSchemes</key><array><string>panecord</string><string>discord</string></array>
</dict></array>
<key>CFBundleDisplayName</key><string>PaneCord</string>
<key>CFBundleExecutable</key><string>PaneCord</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSApplicationCategoryType</key><string>public.app-category.social-networking</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>PaneCordUpdatesEnabled</key><$updates_enabled/>
<key>PaneCordGitRevision</key><string>$revision</string>
<key>PaneCordGitDirty</key><$dirty/>
<key>PaneCordBuildConfiguration</key><string>$configuration</string>
</dict></plist>
PLIST
cp THIRD_PARTY_VOICE_NOTICES.txt "$app/Contents/Resources/"
# Rendered from app/Icon/PaneCord.icon by scripts/build-icon.sh.
cp app/Icon/AppIcon.icns "$app/Contents/Resources/"
# Replace the executable atomically (new inode), so a running copy is never modified in place.
cp "$bin_dir/PaneCord" "$app/Contents/MacOS/.PaneCord.new"
if [[ "$configuration" == "release" ]]; then
  strip -x "$app/Contents/MacOS/.PaneCord.new"
fi
mv -f "$app/Contents/MacOS/.PaneCord.new" "$app/Contents/MacOS/PaneCord"
# SwiftPM emits one resource bundle per target that declares resources. The
# generated accessor looks for it beside the executable, so a bundle left in the
# build directory makes the app trap on launch.
for bundle in "$bin_dir"/*.bundle; do
  [[ -d "$bundle" ]] || continue
  rm -rf "$app/Contents/Resources/$(basename "$bundle")"
  cp -R "$bundle" "$app/Contents/Resources/"
done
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
# Refresh bundle timestamp and LaunchServices so Finder and Dock pick up updated icons.
touch "$app"
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$lsregister" ]]; then
  "$lsregister" -f "$app" >/dev/null 2>&1 || true
fi
