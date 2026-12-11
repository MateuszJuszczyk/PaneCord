#!/bin/bash
# Exercise a real ad hoc release from outside its build tree, without signing in.
set -euo pipefail
app="${1:?Usage: test-release.sh build/rc/PaneCord.app}"
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
ditto "$app" "$work/PaneCord.app"
cd "$work"
app="$work/PaneCord.app"
"$root/scripts/verify-bundle.sh" "$app"
plist="$app/Contents/Info.plist"
[[ "$(plutil -extract PaneCordBuildConfiguration raw -o - "$plist")" == release ]]
export PANECORD_VERSION="$(plutil -extract PaneCordReleaseVersion raw -o - "$plist")"
export PANECORD_TEAM_ID=TESTTEAM01
for mode in --prepare --export; do
  if "$root/scripts/package-release.sh" "$mode" "$app" "$work/export" >gate.log 2>&1 || [[ -e "$work/export" ]]; then
    echo "Unexpected export of an ad hoc build" >&2
    exit 1
  fi
  grep -F 'Expected a Developer ID Application signature' gate.log || { cat gate.log >&2; exit 1; }
done
"$app/Contents/MacOS/PaneCord" --check-bundle > launch.png
sips -g pixelWidth -g pixelHeight launch.png | awk '/pixelWidth:|pixelHeight:/ && $2 >= 640 {ok++} END {exit ok != 2}'
echo "changed" >> "$app/Contents/Resources/THIRD_PARTY_RUST_NOTICES.txt"
if "$root/scripts/verify-bundle.sh" "$app" >tamper.log 2>&1; then
  echo "Unexpected acceptance of a modified resource" >&2
  exit 1
fi
echo "PASS: offline launch, ad hoc distribution rejection and modified-resource rejection"
