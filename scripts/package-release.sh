#!/bin/bash
# Prepare an archive for notarization or export a stapled distribution.
# This script never submits or publishes anything.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
fail() { printf '%s\n' "$*" >&2; exit 1; }
if [[ $# != 3 || ( "$1" != --prepare && "$1" != --export ) ]]; then
  echo "Usage: $0 --prepare|--export /path/to/PaneCord.app new-output-directory" >&2
  exit 2
fi
mode="$1"
app="$2"
out="$3"
[[ -d "$app" && "${app##*/}" == PaneCord.app && ! -L "$app" ]] || fail "Expected a PaneCord.app directory"
[[ ! -e "$out" && ! -L "$out" ]] || fail "Choose a new output directory"
team="${PANECORD_TEAM_ID:-}"
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || fail "Set PANECORD_TEAM_ID to the expected Apple team identifier"
[[ -n "${PANECORD_VERSION:-}" ]] || fail "Set PANECORD_VERSION explicitly"
version="$("$root/scripts/resolve-version.sh")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-.*)?$ && "${version%%-*}" != 0.0.0 ]] || fail "Specify a nonzero, three-component release version"
revision="$(git -C "$root" rev-parse --verify HEAD)"
requirement="anchor apple generic and identifier \"app.panecord.PaneCord\" and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$team\""
verify_release() {
  local bundle="$1" plist="$1/Contents/Info.plist" signature
  "$root/scripts/verify-bundle.sh" "$bundle"
  if LC_ALL=C grep -aqF "$HOME/" "$bundle/Contents/MacOS/PaneCord"; then
    fail "Executable contains a path in the builder's home directory"
  fi
  codesign --verify --deep --strict -R="$requirement" "$bundle" || fail "Expected a Developer ID Application signature from team $team"
  signature="$(codesign -dv --verbose=4 "$bundle" 2>&1)"
  grep -q '^Timestamp=.' <<<"$signature" || fail "Missing trusted timestamp"
  [[ "$(plutil -extract PaneCordBuildConfiguration raw -o - "$plist")" == release ]] || fail "Debug build"
  [[ "$(plutil -extract PaneCordGitDirty raw -o - "$plist")" == false ]] || fail "Modified build"
  [[ "$(plutil -extract PaneCordGitRevision raw -o - "$plist")" == "$revision" ]] || fail "Different source revision"
  [[ "$(plutil -extract PaneCordReleaseVersion raw -o - "$plist")" == "$version" ]] || fail "Different release version"
  [[ "$(plutil -extract CFBundleShortVersionString raw -o - "$plist")" == "${version%%-*}" ]] || fail "Different marketing version"
  if [[ "$mode" == --export ]]; then
    xcrun stapler validate "$bundle"
    spctl --assess --type execute --verbose=4 "$bundle"
  fi
}
verify_release "$app"
stage="$(mktemp -d "$(cd "$(dirname "$out")" && pwd)/.panecord-export.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
base="PaneCord-$version"
if [[ "$mode" == --prepare ]]; then
  archive="$base-for-notarization.zip"
else
  archive="$base-macOS-arm64.zip"
fi
mkdir "$stage/files" "$stage/check"
ditto -c -k --keepParent "$app" "$stage/files/$archive"
ditto -x -k "$stage/files/$archive" "$stage/check"
verify_release "$stage/check/PaneCord.app"
if [[ "$mode" == --export ]]; then
  git -C "$root" archive --format=tar.gz --prefix="$base/" -o "$stage/files/$base-source.tar.gz" "$revision"
  (cd "$stage/files" && shasum -a 256 "$archive" "$base-source.tar.gz" > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
fi
mv "$stage/files" "$out"
printf 'Verified %s/%s at %s\n' "$out" "$archive" "$revision"
