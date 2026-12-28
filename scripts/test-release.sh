#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
version=0.2.0-beta.1
printf '#!/bin/bash\ntouch "$SENT"\n' > "$work/gh"
chmod +x "$work/gh"
export SENT="$work/sent" PATH="$work:$PATH"
for answer in '' wrong; do
  if scripts/publish-release.sh "$version" <<< "$answer"; then exit 1; fi
  [[ ! -e "$SENT" ]]
done
export PANECORD_SIGNING_DIR="$work/signing"
scripts/signing/create.sh --disposable "$PANECORD_SIGNING_DIR"
for n in 1 2; do
  export PANECORD_RELEASE_ROOT="$work/$n"
  scripts/release.sh "$version"
  ditto -x -k "$work/$n/$version/PaneCord-$version-macOS-universal.zip" "$work/$n"
  app="$work/$n/PaneCord.app"
  codesign -d -r- "$app" 2>&1 | grep '^designated =>' > "$work/$n/dr"
done
cmp "$work/1/dr" "$work/2/dr"
cd "$work"
"$app/Contents/MacOS/PaneCord" --check-bundle > launch.png
sips -g pixelWidth -g pixelHeight launch.png | awk '/pixelWidth:|pixelHeight:/ && $2 >= 640 {ok++} END {exit ok != 2}'
cd - >/dev/null
mkdir "$work/wrong"
openssl req -new -x509 -newkey rsa:2048 -nodes -subj /CN=Wrong \
  -keyout "$work/wrong/key" -out "$work/wrong/certificate.pem"
if PANECORD_SIGNING_DIR="$work/wrong" scripts/verify-bundle.sh "$app"; then exit 1; fi
echo changed >> "$app/Contents/Resources/THIRD_PARTY_RUST_NOTICES.txt"
if scripts/verify-bundle.sh "$app"; then exit 1; fi
app="$work/1/PaneCord.app"
codesign --force --sign - --options runtime --entitlements scripts/PaneCord.entitlements "$app"
if scripts/verify-bundle.sh "$app"; then exit 1; fi
echo "PASS: confirmation, stable requirement, offline launch, wrong leaf, tamper and ad hoc rejection"
