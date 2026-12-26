#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PANECORD_VERSION="${1:?Usage: scripts/release.sh VERSION}"
version="$(scripts/resolve-version.sh)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-.*)?$ && "${version%%-*}" != 0.0.0 ]]
revision="$(git rev-parse HEAD)"
status="$(git status --porcelain --untracked-files=all)"
[[ -z "$status" ]] || { echo "Commit changes first" >&2; exit 1; }
export PANECORD_SIGNING_DIR="${PANECORD_SIGNING_DIR:-$HOME/Library/PaneCordSigning}"
source scripts/signing/identity.sh
export PANECORD_UPDATES_ENABLED=true PANECORD_REGISTER_APP=0
out="${PANECORD_RELEASE_ROOT:-build/releases}"
mkdir -p "$out"
[[ ! -e "$out/$version" ]]
stage="$(mktemp -d /private/tmp/panecord.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT
scripts/bundle-app.sh release "$stage"
[[ "$(git rev-parse HEAD)" == "$revision" ]]
scripts/package-release.sh "$stage/PaneCord.app" "$out/$version"
