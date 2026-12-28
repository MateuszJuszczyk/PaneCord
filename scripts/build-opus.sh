#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$root/build/opus-native"
sdk="${OPUS_SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
version=1.6.1
sha=6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1
arches="${PANECORD_ARCHS:-arm64 x86_64}"
[[ -d "$sdk" ]] || { echo 'Requires a macOS SDK' >&2; exit 1; }
# Include the script hash and architecture list so changes to compiler options
# also invalidate the archive.
stamp="$work/install/.build-inputs"
inputs="$(printf '%s\n' "$version" "$sha" "$sdk" "$arches" "$(xcrun clang --version)" "$(shasum -a 256 < "$0")")"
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
libs=()
first_prefix=""
for arch in $arches; do
  case "$arch" in
    arm64) host=aarch64-apple-darwin ;;
    x86_64) host=x86_64-apple-darwin ;;
    *) echo "Unsupported Opus architecture: $arch" >&2; exit 2 ;;
  esac
  build="$work/build-$arch"
  prefix="$work/install-$arch"
  rm -rf "$build" "$prefix"
  mkdir -p "$build"
  (
    cd "$build"
    export SDKROOT="$sdk" MACOSX_DEPLOYMENT_TARGET=13.0
    export CC="xcrun clang -arch $arch"
    export CFLAGS="-arch $arch -isysroot $sdk -O2"
    export LDFLAGS="-arch $arch -isysroot $sdk"
    "$work/source/configure" --prefix="$prefix" --host="$host" --disable-shared --enable-static --disable-extra-programs --disable-doc
    make -j "${OPUS_BUILD_JOBS:-4}"
    make install
  )
  libs+=("$prefix/lib/libopus.a")
  if [[ -z "$first_prefix" ]]; then first_prefix="$prefix"; fi
done
mkdir -p "$work/install/lib" "$work/install/include"
cp -R "$first_prefix/include/." "$work/install/include/"
if (( ${#libs[@]} > 1 )); then
  xcrun lipo -create "${libs[@]}" -output "$work/install/lib/libopus.a"
else
  cp "${libs[0]}" "$work/install/lib/libopus.a"
fi
printf '%s\n' "$inputs" > "$stamp"
