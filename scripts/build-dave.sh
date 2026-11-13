#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$root/build/dave-native"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
revision=b5463c443df74db75a713c775b09a847621e6d62
[[ -d "$sdk" ]] || { echo "Missing SDK: $sdk" >&2; exit 1; }
[[ "$(uname -m)" == arm64 ]] || { echo 'This build requires macOS arm64' >&2; exit 1; }
export SDKROOT="$sdk" MACOSX_DEPLOYMENT_TARGET=13.0
export VCPKG_DEFAULT_BINARY_CACHE="$work/cache"
mkdir -p "$work/cache"
if [[ ! -d "$work/source/.git" ]]; then
  git clone https://github.com/discord/libdave.git "$work/source"
fi
if [[ -n "$(git -C "$work/source" status --porcelain --untracked-files=no)" ]]; then
  echo 'Cached libdave sources contain local modifications; refusing an unpinned build.' >&2
  exit 1
fi
git -C "$work/source" fetch origin "$revision"
git -C "$work/source" checkout --detach "$revision"
[[ "$(git -C "$work/source" rev-parse HEAD)" == "$revision" ]]
git -C "$work/source" submodule update --init cpp/vcpkg
if [[ ! -x "$work/source/cpp/vcpkg/vcpkg" ]]; then
  "$work/source/cpp/vcpkg/bootstrap-vcpkg.sh" -disableMetrics
fi
"$work/source/cpp/vcpkg/vcpkg" install pkgconf:arm64-osx --x-install-root="$work/host"
mkdir -p "$work/bin"
ln -sf "$work/host/arm64-osx/tools/pkgconf/pkgconf" "$work/bin/pkg-config"
export PATH="$work/bin:$PATH"
# CMake itself is a pinned public build dependency, installed only in build/.
printf "%s\n" "cmake==3.31.6 --hash=sha256:da9d4fd9abd571fd016ddb27da0428b10277010b23bb21e3678f8b9e96e1686e" > "$work/cmake-requirements.txt"
python3 -m pip install --disable-pip-version-check --require-hashes --target "$work/tools" -r "$work/cmake-requirements.txt"
cmake="$work/tools/cmake/data/bin/cmake"
"$cmake" -S "$work/source/cpp" -B "$work/cmake" \
  -DCMAKE_TOOLCHAIN_FILE="$work/source/cpp/vcpkg/scripts/buildsystems/vcpkg.cmake" \
  -DVCPKG_MANIFEST_DIR="$work/source/cpp/vcpkg-alts/openssl_3" \
  -DVCPKG_TARGET_TRIPLET=arm64-osx -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_BUILD_TYPE=Debug -DBUILD_SHARED_LIBS=OFF \
  -DPERSISTENT_KEYS=OFF -DTESTING=OFF
"$cmake" --build "$work/cmake" --config Debug --parallel "${DAVE_BUILD_JOBS:-4}"
mkdir -p "$work/lib" "$work/include/dave"
cp "$work/source/cpp/includes/dave/dave.h" "$work/include/dave/dave.h"
# The installed debug dependency archives form one linkable static archive.
find "$work/cmake/vcpkg_installed/arm64-osx/debug/lib" -name '*.a' ! -name '*gtest*' ! -name '*gmock*' -print > "$work/archives.txt"
printf '%s\n' "$work/cmake/libdave.a" >> "$work/archives.txt"
xcrun libtool -static -o "$work/lib/libPaneCordDaveDependencies.a" -filelist "$work/archives.txt"
