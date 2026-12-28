#!/bin/bash
# Inspect a completed local bundle without launching it or registering URL schemes.
set -euo pipefail
app="${1:?Usage: verify-bundle.sh /path/to/PaneCord.app}"
root="$(cd "$(dirname "$0")/.." && pwd)"
plist="$app/Contents/Info.plist"
resources="$app/Contents/Resources"
kit="$resources/PaneCord_PaneCordKit.bundle"
if [[ -d "$kit/Contents/Resources" ]]; then kit="$kit/Contents/Resources"; fi
binary="$app/Contents/MacOS/PaneCord"
read_key() { plutil -extract "$1" raw -o - "$plist"; }
codesign --verify --strict "$app"
[[ -x "$binary" && -s "$resources/AppIcon.icns" && -s "$kit/Twemoji.pack" ]]
[[ "$(read_key CFBundleIdentifier)" == app.panecord.PaneCord ]]
[[ "$(read_key CFBundleExecutable)" == PaneCord ]]
[[ "$(read_key CFBundleVersion)" =~ ^[1-9][0-9]*$ ]]
[[ "$(read_key PaneCordGitRevision)" =~ ^([a-f0-9]{40}|[a-f0-9]{64})$ ]]
[[ "$(read_key PaneCordGitDirty)" =~ ^(true|false)$ ]]
[[ "$(read_key PaneCordBuildConfiguration)" =~ ^(debug|release)$ ]]
[[ "$(read_key CFBundleShortVersionString)" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ -n "$(read_key PaneCordReleaseVersion)" ]]
[[ "$(read_key LSMinimumSystemVersion)" == 26.0 ]]
lipo "$binary" -verify_arch arm64 x86_64
if [[ "$(read_key PaneCordBuildConfiguration)" == release ]]; then
  signature="$(codesign -dv --verbose=4 "$app" 2>&1)"
  [[ "$signature" == *"runtime)"* ]]
  codesign -d --entitlements - --xml "$app" 2>/dev/null | python3 -c '
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    if plistlib.load(f) != plistlib.loads(sys.stdin.buffer.read()):
        raise SystemExit("Unexpected release entitlements")
' "$root/scripts/PaneCord.entitlements"
  if LC_ALL=C grep -aqF 'panecordLogin' "$binary"; then
    echo "Hosted sign-in observer present in distribution build" >&2
    exit 1
  fi
fi
[[ -n "$(read_key NSMicrophoneUsageDescription)" && -n "$(read_key NSCameraUsageDescription)" ]]
[[ "$(read_key CFBundleURLTypes.0.CFBundleURLSchemes.0)" == panecord ]]
[[ "$(read_key CFBundleURLTypes.0.CFBundleURLSchemes.1)" == discord ]]
[[ -s "$resources/THIRD_PARTY_RUST_NOTICES.txt" ]]
for notice in LICENSE THIRD_PARTY_{VOICE,TRANSPORT,ARTWORK}_NOTICES.txt; do
  cmp "$root/$notice" "$resources/$notice"
done
for language in "$root"/app/Sources/PaneCordKit/Resources/*.lproj; do
  strings="$kit/$(basename "$language")/Localizable.strings"
  [[ -s "$strings" ]]
  plutil -lint "$strings" >/dev/null
done
# This build statically links the core and its codecs. All other libraries are system ones.
for arch in arm64 x86_64; do
  otool -arch "$arch" -L "$binary" | awk 'NR > 1 && $1 !~ /^\/(System\/Library|usr\/lib)\// {
    print "Unexpected dynamic dependency: " $1 > "/dev/stderr"; failed=1
  } END {exit failed}'
done
printf 'PaneCord %s (%s) %s revision=%s dirty=%s\n' "$(read_key CFBundleShortVersionString)" \
  "$(read_key CFBundleVersion)" "$(read_key PaneCordBuildConfiguration)" \
  "$(read_key PaneCordGitRevision)" "$(read_key PaneCordGitDirty)"
if [[ -n "${PANECORD_SIGNING_DIR:-}" ]]; then
  source "$root/scripts/signing/identity.sh"
  codesign --verify --deep --strict -R="$requirement" "$app"
  actual="$(codesign -d -r- "$app" 2>&1 | sed -n 's/^designated => //p')"
  [[ "$(printf '%s' "$actual" | tr A-F a-f)" == "$(printf '%s' "$requirement" | tr A-F a-f)" ]]
  [[ "$(read_key PaneCordUpdatesEnabled)" == true ]]
  python3 - "$binary" "$HOME" <<'PY'
import os, pathlib, sys
data = pathlib.Path(sys.argv[1]).read_bytes()
if any(prefix in data for prefix in (b"/Users/", os.fsencode(sys.argv[2] + "/"))):
    raise SystemExit("Executable contains a home directory path")
PY
fi
