#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$root/build/opus-native"
sdk="${OPUS_SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
version=1.6.1
sha=6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1
[[ "$(uname -m)" == arm64 && -d "$sdk" ]] || { echo 'Requires macOS arm64 and a macOS SDK' >&2; exit 1; }
# Include the script hash so changes to compiler options also invalidate the archive.
stamp="$work/install/.build-inputs"
inputs="$(printf '%s\n' "$version" "$sha" "$sdk" "$(uname -m)" "$(xcrun clang --version)" "$(shasum -a 256 < "$0")")"
if [[ "${1:-}" == "--if-needed" && -f "$work/install/lib/libopus.a" && -f "$stamp" && "$(cat "$stamp")" == "$inputs" ]]; then
  exit 0
fi
mkdir -p "$work"
archive="$work/opus-$version.tar.gz"
if [[ ! -f "$archive" ]]; then
  curl --fail --location --retry 3 "https://downloads.xiph.org/releases/opus/opus-$version.tar.gz" -o "$archive.tmp"
  mv "$archive.tmp" "$archive"
fi
printf '%s  %s\n' "$sha" "$archive" | shasum -a 256 -c -
rm -rf "$work/source" "$work/install"
mkdir -p "$work/source" "$work/install"
tar -xzf "$archive" --strip-components=1 -C "$work/source"
export SDKROOT="$sdk" MACOSX_DEPLOYMENT_TARGET=13.0
export CFLAGS="-arch arm64 -isysroot $sdk -O2" LDFLAGS="-arch arm64 -isysroot $sdk"
(cd "$work/source" && ./configure --prefix="$work/install" --disable-shared --enable-static --disable-extra-programs --disable-doc && make -j "${OPUS_BUILD_JOBS:-4}" && make install)
printf '%s\n' "$inputs" > "$stamp"
