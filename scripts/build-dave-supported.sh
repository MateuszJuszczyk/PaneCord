#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$root/build/dave-supported"
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
revision=b5463c443df74db75a713c775b09a847621e6d62
[[ -d "$sdk" && "$(uname -m)" == arm64 ]] || { echo 'Requires macOS arm64 and SDK 26.5' >&2; exit 1; }
export SDKROOT="$sdk" MACOSX_DEPLOYMENT_TARGET=13.0
export VCPKG_DEFAULT_BINARY_CACHE="$work/cache"
mkdir -p "$work/cache"
rm -rf "$work/lib" "$work/include" "$work/notices" "$work/smoke"
if [[ ! -d "$work/source/.git" ]]; then git clone https://github.com/discord/libdave.git "$work/source"; fi
[[ -z "$(git -C "$work/source" status --porcelain --untracked-files=no)" ]] || { echo 'Modified source; refusing build' >&2; exit 1; }
git -C "$work/source" fetch origin "$revision"
git -C "$work/source" checkout --detach "$revision"
git -C "$work/source" submodule update --init cpp/vcpkg
[[ "$(git -C "$work/source/cpp/vcpkg" rev-parse HEAD)" == 16c71a39e5a0fc0bdb3fad03beef8f38ee00ee3b ]]
[[ -z "$(git -C "$work/source/cpp/vcpkg" status --porcelain --untracked-files=no)" ]] || { echo 'Modified vcpkg source' >&2; exit 1; }
[[ -x "$work/source/cpp/vcpkg/vcpkg" ]] || "$work/source/cpp/vcpkg/bootstrap-vcpkg.sh" -disableMetrics
printf '%s\n' 'cmake==3.31.6 --hash=sha256:da9d4fd9abd571fd016ddb27da0428b10277010b23bb21e3678f8b9e96e1686e' > "$work/cmake-requirements.txt"
python3 -m pip install --disable-pip-version-check --require-hashes --target "$work/tools" -r "$work/cmake-requirements.txt"
cmake="$work/tools/cmake/data/bin/cmake"
mkdir -p "$work/manifest"
cat > "$work/manifest/vcpkg.json" <<JSON
{"name":"libdave","version-string":"1","builtin-baseline":"d07689ef165f033de5c0710e4f67c193a85373e1","dependencies":["openssl","gtest",{"name":"mlspp","features":["openssl"]}]}
JSON
"$work/source/cpp/vcpkg/vcpkg" install pkgconf:arm64-osx --x-install-root="$work/host"
mkdir -p "$work/bin"
ln -sf "$work/host/arm64-osx/tools/pkgconf/pkgconf" "$work/bin/pkg-config"
export PATH="$work/bin:$PATH"
"$cmake" -S "$work/source/cpp" -B "$work/cmake" \
 -DCMAKE_TOOLCHAIN_FILE="$work/source/cpp/vcpkg/scripts/buildsystems/vcpkg.cmake" \
 -DVCPKG_MANIFEST_DIR="$work/manifest" \
 -DVCPKG_OVERLAY_PORTS="$root/native/DaveSupportedBuild/overlay-ports;$work/source/cpp/vcpkg-alts/overlay-ports" \
 -DVCPKG_TARGET_TRIPLET=arm64-osx -DCMAKE_OSX_ARCHITECTURES=arm64 \
 -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_BUILD_TYPE=Debug -DBUILD_SHARED_LIBS=OFF \
 -DPERSISTENT_KEYS=OFF -DTESTING=ON
"$cmake" --build "$work/cmake" --parallel "${DAVE_BUILD_JOBS:-4}"
checks="$(mktemp -d "$work/checks.XXXXXX")"
trap 'rm -rf "$checks"' EXIT
if "$work/tools/cmake/data/bin/ctest" --test-dir "$work/cmake/test" --no-tests=error > "$checks/tests.log" 2>&1; then
  echo 'Upstream libdave test executables passed.'
else
  echo 'Upstream tests failed; diagnostic payload suppressed because it may contain MLS material.' >&2
  exit 1
fi
mkdir -p "$work/lib" "$work/include/dave" "$work/notices"
cp "$work/source/cpp/includes/dave/dave.h" "$work/include/dave/"
find "$work/cmake/vcpkg_installed/arm64-osx/debug/lib" -name '*.a' ! -name '*gtest*' ! -name '*gmock*' -print > "$work/archives.txt"
printf '%s\n' "$work/cmake/libdave.a" >> "$work/archives.txt"
xcrun libtool -static -o "$work/lib/libPaneCordDaveDependencies.a" -filelist "$work/archives.txt"
cp "$work/source/LICENSE" "$work/notices/libdave.txt"
for dep in openssl mlspp nlohmann-json; do cp "$work/cmake/vcpkg_installed/arm64-osx/share/$dep/copyright" "$work/notices/$dep.txt"; done
xcrun clang -arch arm64 -DDAVE_STATIC -I"$work/include" -I"$work/cmake/vcpkg_installed/arm64-osx/include" -c "$root/native/DaveSupportedBuild/smoke.c" -o "$work/smoke.o"
xcrun clang++ -arch arm64 "$work/smoke.o" "$work/lib/libPaneCordDaveDependencies.a" -o "$work/smoke"
"$work/smoke"
