#!/bin/bash
# Usage: scripts/bundle-app.sh [debug|release] [output-dir]
# Writes <output-dir>/PaneCord.app (default: build/PaneCord.app).
# Environment:
#   PANECORD_VERSION          Bundle version, e.g. 0.2.0 or v0.2.0-beta.1. Default: the git tag
#                             (scripts/resolve-version.sh).
#   PANECORD_UPDATES_ENABLED  true|false: whether the app checks GitHub for newer releases.
#                             Default: false while the repository is private (GitHub answers 404
#                             to the unauthenticated check). Set true once releases are public.
#   PANECORD_REGISTER_APP    Set to 0 for temporary verification builds.
#   PANECORD_BUILD_NUMBER    Positive integer, defaults to the revision count.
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
short_version="${version%%-*}"
if [[ "$short_version" =~ ^[0-9]+\.[0-9]+$ ]]; then short_version="$short_version.0"; fi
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
# SwiftPM has no Xcode project settings. `--arch` needs Xcode's xcbuild, which
# Command Line Tools-only machines lack, so build each deployment-targeted
# slice with `--triple` and combine the executables with lipo below.
build_args=(-c "$configuration" --package-path app)
if [[ -n "${PANECORD_SIGNING_DIR:-}" ]]; then
  # SwiftPM embeds a fallback resource path in the executable.
  build_args+=(--scratch-path "$out_dir/swift" -Xswiftc -file-prefix-map -Xswiftc "$HOME=/builder")
fi
bin_dirs=()
for arch in arm64 x86_64; do
  slice_args=("${build_args[@]}" --triple "$arch-apple-macosx26.0")
  scripts/swiftw build "${slice_args[@]}"
  bin_dirs+=("$(scripts/swiftw build "${slice_args[@]}" --show-bin-path)")
done
bin_dir="${bin_dirs[0]}"
revision_after="$(git rev-parse --verify HEAD)"
source_status_after="$(git status --porcelain --untracked-files=all)"
if [[ -n "$source_status_before" || -n "$source_status_after" || "$revision" != "$revision_after" ]]; then
  dirty=true
else
  dirty=false
fi
mkdir -p "$out_dir"
stage="$(mktemp -d "$out_dir/.panecord-stage.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/PaneCord.app"
build_number="${PANECORD_BUILD_NUMBER:-$(git rev-list --count HEAD)}"
[[ "$build_number" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid build number" >&2; exit 2; }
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
<key>CFBundleVersion</key><string>$build_number</string>
<key>CFBundleShortVersionString</key><string>$short_version</string>
<key>PaneCordReleaseVersion</key><string>$version</string>
<key>PaneCordUpdatesEnabled</key><$updates_enabled/>
<key>PaneCordGitRevision</key><string>$revision</string>
<key>PaneCordGitDirty</key><$dirty/>
<key>PaneCordBuildConfiguration</key><string>$configuration</string>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
cp LICENSE THIRD_PARTY_{VOICE,TRANSPORT,ARTWORK}_NOTICES.txt "$app/Contents/Resources/"
python3 scripts/collect-notices.py > "$app/Contents/Resources/THIRD_PARTY_RUST_NOTICES.txt"
# Rendered from app/Icon/PaneCord.icon by scripts/build-icon.sh.
cp app/Icon/AppIcon.icns "$app/Contents/Resources/"
# Replace the executable atomically (new inode), so a running copy is never modified in place.
slices=()
for dir in "${bin_dirs[@]}"; do slices+=("$dir/PaneCord"); done
if (( ${#slices[@]} > 1 )); then
  xcrun lipo -create "${slices[@]}" -output "$app/Contents/MacOS/.PaneCord.new"
  chmod 755 "$app/Contents/MacOS/.PaneCord.new"
else
  cp "${slices[0]}" "$app/Contents/MacOS/.PaneCord.new"
fi
if [[ "$configuration" == "release" ]]; then
  strip -x "$app/Contents/MacOS/.PaneCord.new"
fi
mv -f "$app/Contents/MacOS/.PaneCord.new" "$app/Contents/MacOS/PaneCord"
# Copy only the resource bundle declared by the app. A prior build may have
# left other targets or test fixtures in the same SwiftPM products directory.
cp -R "$bin_dir/PaneCord_PaneCordKit.bundle" "$app/Contents/Resources/"
signing_identity="${PANECORD_CODESIGN_IDENTITY:--}"
if [[ "$configuration" == release ]]; then
  flags=(--options runtime --entitlements scripts/PaneCord.entitlements)
  if [[ -n "${PANECORD_SIGNING_DIR:-}" ]]; then
    source scripts/signing/identity.sh
    signing_identity="$leaf"
    flags+=(--keychain "$keychain" --timestamp=none -r="designated => $requirement")
  elif [[ "$signing_identity" != "-" ]]; then
    flags+=(--timestamp)
  fi
  codesign --force --sign "$signing_identity" "${flags[@]}" "$app"
else
  codesign --force --sign "$signing_identity" "$app"
fi
scripts/verify-bundle.sh "$app"
requirements="$(codesign -d -r- "$app" 2>&1)"
printf '%s\n' "$requirements"
if printf '%s\n' "$requirements" | /usr/bin/grep -Eq '^(# )?designated => identifier "[^"]+"[[:space:]]*$'; then
  echo "Refusing identifier-only designated requirement" >&2
  exit 1
fi
# Same-volume atomic swap. The EXIT trap removes the old bundle only after success.
scripts/swiftw scripts/install-bundle.swift "$app" "$out_dir/PaneCord.app"
app="$out_dir/PaneCord.app"
# Refresh bundle timestamp and LaunchServices so Finder and Dock pick up updated icons.
touch "$app"
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ "${PANECORD_REGISTER_APP:-1}" != 0 && -x "$lsregister" ]]; then
  "$lsregister" -f "$app" >/dev/null 2>&1 || true
fi
