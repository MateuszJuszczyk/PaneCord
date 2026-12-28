#!/bin/bash
# Export a verified local distribution.
# This script never submits or publishes anything.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
fail() { printf '%s\n' "$*" >&2; exit 1; }
if [[ $# != 2 ]]; then
  echo "Usage: $0 /path/to/PaneCord.app new-output-directory" >&2
  exit 2
fi
app="$1"
out="$2"
[[ -d "$app" && "${app##*/}" == PaneCord.app && ! -L "$app" ]] || fail "Expected a PaneCord.app directory"
[[ ! -e "$out" && ! -L "$out" ]] || fail "Choose a new output directory"
source "$root/scripts/signing/identity.sh"
[[ -n "${PANECORD_VERSION:-}" ]] || fail "Set PANECORD_VERSION explicitly"
version="$("$root/scripts/resolve-version.sh")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-.*)?$ && "${version%%-*}" != 0.0.0 ]] || fail "Specify a nonzero, three-component release version"
revision="$(git -C "$root" rev-parse --verify HEAD)"
verify_release() {
  local bundle="$1" plist="$1/Contents/Info.plist"
  PANECORD_SIGNING_DIR="$dir" "$root/scripts/verify-bundle.sh" "$bundle"
  [[ "$(plutil -extract PaneCordBuildConfiguration raw -o - "$plist")" == release ]] || fail "Debug build"
  [[ "$(plutil -extract PaneCordGitDirty raw -o - "$plist")" == false ]] || fail "Modified build"
  [[ "$(plutil -extract PaneCordGitRevision raw -o - "$plist")" == "$revision" ]] || fail "Different source revision"
  [[ "$(plutil -extract PaneCordReleaseVersion raw -o - "$plist")" == "$version" ]] || fail "Different release version"
  [[ "$(plutil -extract CFBundleShortVersionString raw -o - "$plist")" == "${version%%-*}" ]] || fail "Different marketing version"

}
verify_release "$app"
stage="$(mktemp -d "$(cd "$(dirname "$out")" && pwd)/.panecord-export.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
base="PaneCord-$version"
archive="$base-macOS-universal.zip"
mkdir "$stage/files" "$stage/check"
ditto -c -k --keepParent "$app" "$stage/files/$archive"
ditto -x -k "$stage/files/$archive" "$stage/check"
verify_release "$stage/check/PaneCord.app"
git -C "$root" archive --format=tar.gz --prefix="$base/" -o "$stage/files/$base-source.tar.gz" "$revision"
(cd "$stage/files" && shasum -a 256 "$archive" "$base-source.tar.gz" > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
"$root/packaging/homebrew/render.sh" "$version" "$stage/files/$archive" > "$stage/files/panecord.rb"
mv "$stage/files" "$out"
printf 'Verified %s/%s at %s\n' "$out" "$archive" "$revision"
