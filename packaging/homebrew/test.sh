#!/bin/bash
# Interactive on a disposable macOS 26 account. Run from Terminal, optionally
# piping combined output through tee. Only approve the two v1 launches.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $# == 0 && -t 0 ]] || { echo "Run interactively without arguments" >&2; exit 2; }
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_AUTOREMOVE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
unset HOMEBREW_CASK_OPTS PANECORD_SIGNING_DIR
work="$(mktemp -d /private/tmp/pc-brew.XXXXXXXX)"
export XDG_CONFIG_HOME="$work/config"
suffix="$(uuidgen | tr '[:upper:]' '[:lower:]')"
tap="local/pc-$suffix"
appdir="$work/apps"
mkdir "$appdir"
active=""
tapped=false
cleanup() {
  set +e
  if [[ -n "$active" ]]; then brew uninstall --cask "$active"; fi
  if $tapped; then brew untap "$tap"; fi
  rm -rf "$work"
}
trap cleanup EXIT
brew tap-new --no-git "$tap"
tapped=true
brew trust --tap "$tap"
repo="$(brew --repository "$tap")"
for signer in a b; do
  scripts/signing/create.sh --disposable "$work/$signer"
done

# A tiny inert executable avoids running PaneCord's hard-coded production paths.
package() {
  local version="$1" dir="$work/$2" zip="$work/$token-$1.zip"
  local bundle="$work/$version/$token.app" plist leaf
  mkdir -p "$bundle/Contents/MacOS"
  plist="$bundle/Contents/Info.plist"
  plutil -create xml1 "$plist"
  plutil -insert CFBundleIdentifier -string "$id" "$plist"
  plutil -insert CFBundleExecutable -string probe "$plist"
  plutil -insert CFBundlePackageType -string APPL "$plist"
  plutil -insert CFBundleVersion -string "$version" "$plist"
  plutil -insert CFBundleShortVersionString -string "$version" "$plist"
  echo "int main(void) { volatile int version = ${version%%.*}; return version < 1; }" | clang -x c - -o "$bundle/Contents/MacOS/probe"
  leaf="$(openssl x509 -in "$dir/certificate.pem" -outform DER | shasum | awk '{print $1}')"
  codesign --force --sign "$leaf" --keychain "$dir/release.keychain-db" --timestamp=none \
    -r="designated => identifier \"$id\" and certificate leaf = H\"$leaf\"" "$bundle"
  ditto -c -k --keepParent "$bundle" "$zip"
  packaging/homebrew/render.sh "$version" "$zip" | sed \
    -e "s|^  url .*|  url \"file://$zip\"|" \
    -e "s/\"panecord\"/\"$token\"/" -e "s/app\.panecord\.PaneCord/$id/g" \
    -e "s/PaneCord/$token/g" > "$cask"
  # Reject any new or unconverted cleanup targets before Homebrew sees them.
  diff -u - <(sed -n '/^  zap /,/^  ]/p' "$cask") <<ZAP
  zap trash: [
    "~/Library/Application Support/$token",
    "~/Library/Caches/$id",
    "~/Library/Caches/$token",
    "~/Library/HTTPStorages/$id",
    "~/Library/HTTPStorages/$id.binarycookies",
    "~/Library/Preferences/$id.plist",
  ]
ZAP
}

check() {
  local plist="$app/Contents/Info.plist" status flags
  [[ "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" == "$id" ]]
  [[ "$(plutil -extract CFBundleShortVersionString raw -o - "$plist")" == "$1" ]]
  codesign --verify --strict "$app"
  # Read only. Homebrew Cask::Quarantine::USER_APPROVED_FLAG is 0x0040.
  status="$(/usr/bin/xattr -p com.apple.quarantine "$app")"
  flags="${status%%;*}"
  echo "$token $1 quarantine flags $flags (expected approval $2)"
  [[ "$flags" =~ ^[[:xdigit:]]+$ && $(( (16#$flags & 64) / 64 )) == "$2" ]]
}

for signer in a b; do
  token="pc-test-$suffix-$signer"
  id="test.invalid.$token"
  app="$appdir/$token.app"
  cask="$repo/Casks/$token.rb"
  [[ "$id" == test.invalid.pc-test-* && "$id" != app.panecord.PaneCord ]]
  [[ "$(cd "$appdir" && pwd -P)" == "$work/apps" && "$appdir" != /Applications* ]]
  package 1.0.0 a
  active="$tap/$token"
  set -x
  brew install --cask --appdir="$appdir" "$active"
  set +x
  check 1.0.0 0
  echo "Open $app, then use System Settings > Privacy & Security > Open Anyway."
  read -r -p "After approving version 1, press Return. "
  check 1.0.0 1
  marker="$HOME/Library/Caches/$id"
  mkdir "$marker"
  touch "$marker/probe"
  package 2.0.0 "$signer"
  set -x
  brew upgrade --cask --greedy --appdir="$appdir" "$active"
  set +x
  expected=0
  if [[ "$signer" == a ]]; then expected=1; fi
  check 2.0.0 "$expected"
  [[ -f "$marker/probe" ]]
  set -x
  brew uninstall --cask --zap "$active"
  set +x
  active=""
  [[ ! -e "$app" && ! -e "$marker" ]]
done
