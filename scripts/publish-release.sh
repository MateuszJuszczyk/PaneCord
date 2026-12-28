#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PANECORD_VERSION="${1:?Usage: scripts/publish-release.sh VERSION}"
version="$(scripts/resolve-version.sh)"
printf 'Type %s to publish to GitHub: ' "$version" >&2
IFS= read -r answer
[[ "$answer" == "$version" ]] || exit 1
unset PANECORD_SIGNING_DIR
out="${PANECORD_RELEASE_ROOT:-build/releases}/$version"
base="PaneCord-$version"
zip="$base-macOS-universal.zip"
source_file="$base-source.tar.gz"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
revision="$(git rev-parse HEAD)"
cp "$out/$zip" "$out/$source_file" "$out/SHA256SUMS" "$stage/"
(cd "$stage" && shasum -a 256 "$zip" "$source_file" | cmp - SHA256SUMS)
packaging/homebrew/render.sh "$version" "$stage/$zip" | cmp - "$out/panecord.rb"
ditto -x -k "$stage/$zip" "$stage/unpacked"
scripts/package-release.sh "$stage/unpacked/PaneCord.app" "$stage/check"
cmp "$stage/$source_file" "$stage/check/$source_file"
[[ "$(git rev-parse HEAD)" == "$revision" ]]
flags=(--target "$revision" --generate-notes)
if [[ "$version" == *-* ]]; then flags+=(--prerelease); fi
gh release create --repo MateuszJuszczyk/PaneCord "v$version" "${flags[@]}" "$stage/$zip" "$stage/$source_file" "$stage/SHA256SUMS"
