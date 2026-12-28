#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$root/build/dave-supported"
if [[ -n "${DAVE_SDKROOT:-}" ]]; then
  sdk="$DAVE_SDKROOT"
elif [[ -n "${SDKROOT:-}" && -d "$SDKROOT" ]]; then
  sdk="$SDKROOT"
elif [[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ]]; then
  sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
else
  sdk="$(xcrun --sdk macosx --show-sdk-path)"
fi
revision=b5463c443df74db75a713c775b09a847621e6d62
arches="${PANECORD_ARCHS:-arm64 x86_64}"
host_arch="$(uname -m)"
case "$host_arch" in
  arm64) host_triplet=arm64-osx ;;
  x86_64) host_triplet=x64-osx ;;
  *) echo "Unsupported host architecture: $host_arch" >&2; exit 1 ;;
esac
[[ -d "$sdk" ]] || { echo "Requires a macOS SDK (tried $sdk)" >&2; exit 1; }
export SDKROOT="$sdk" MACOSX_DEPLOYMENT_TARGET=13.0
export VCPKG_DEFAULT_BINARY_CACHE="$work/cache"
mkdir -p "$work/cache"
rm -rf "$work/lib" "$work/include" "$work/notices" "$work/smoke" \
  "$work/cmake" "$work/cmake-"* "$work/lib-"* "$work/smoke-"* "$work/host" "$work/bin"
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
"$work/source/cpp/vcpkg/vcpkg" install "pkgconf:$host_triplet" --x-install-root="$work/host"
mkdir -p "$work/bin"
ln -sf "$work/host/$host_triplet/tools/pkgconf/pkgconf" "$work/bin/pkg-config"
export PATH="$work/bin:$PATH"
checks="$(mktemp -d "$work/checks.XXXXXX")"
trap 'rm -rf "$checks"' EXIT
libs=()
first_prefix=""
host_prefix=""
for arch in $arches; do
  case "$arch" in
    arm64) triplet=arm64-osx ;;
    x86_64) triplet=x64-osx ;;
    *) echo "Unsupported libdave architecture: $arch" >&2; exit 2 ;;
  esac
  build="$work/cmake-$arch"
  "$cmake" -S "$work/source/cpp" -B "$build" \
   -DCMAKE_TOOLCHAIN_FILE="$work/source/cpp/vcpkg/scripts/buildsystems/vcpkg.cmake" \
   -DVCPKG_MANIFEST_DIR="$work/manifest" \
   -DVCPKG_OVERLAY_PORTS="$root/native/DaveSupportedBuild/overlay-ports;$work/source/cpp/vcpkg-alts/overlay-ports" \
   -DVCPKG_TARGET_TRIPLET="$triplet" -DVCPKG_HOST_TRIPLET="$host_triplet" \
   -DCMAKE_OSX_ARCHITECTURES="$arch" \
   -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_BUILD_TYPE=Debug -DBUILD_SHARED_LIBS=OFF \
   -DPERSISTENT_KEYS=OFF -DTESTING=ON
  "$cmake" --build "$build" --parallel "${DAVE_BUILD_JOBS:-4}"
  if [[ "$arch" == "$host_arch" ]]; then
    if "$work/tools/cmake/data/bin/ctest" --test-dir "$build/test" --no-tests=error > "$checks/tests-$arch.log" 2>&1; then
      echo "Upstream libdave test executables passed ($arch)."
    else
      echo 'Upstream tests failed; diagnostic payload suppressed because it may contain MLS material.' >&2
      exit 1
    fi
  else
    echo "Skipping upstream test execution for cross-built $arch slice."
  fi
  mkdir -p "$work/lib-$arch"
  find "$build/vcpkg_installed/$triplet/debug/lib" -name '*.a' ! -name '*gtest*' ! -name '*gmock*' -print > "$work/archives-$arch.txt"
  printf '%s\n' "$build/libdave.a" >> "$work/archives-$arch.txt"
  xcrun libtool -static -o "$work/lib-$arch/libPaneCordDaveDependencies.a" -filelist "$work/archives-$arch.txt"
  libs+=("$work/lib-$arch/libPaneCordDaveDependencies.a")
  prefix="$build/vcpkg_installed/$triplet"
  if [[ -z "$first_prefix" ]]; then first_prefix="$prefix"; fi
  if [[ "$arch" == "$host_arch" ]]; then host_prefix="$prefix"; fi
done
prefix="${host_prefix:-$first_prefix}"
mkdir -p "$work/lib" "$work/include" "$work/notices"
cp -R "$prefix/include/." "$work/include/"
mkdir -p "$work/include/dave"
cp "$work/source/cpp/includes/dave/dave.h" "$work/include/dave/"
if (( ${#libs[@]} > 1 )); then
  xcrun lipo -create "${libs[@]}" -output "$work/lib/libPaneCordDaveDependencies.a"
else
  cp "${libs[0]}" "$work/lib/libPaneCordDaveDependencies.a"
fi
cp "$work/source/LICENSE" "$work/notices/libdave.txt"
for dep in openssl mlspp nlohmann-json; do cp "$prefix/share/$dep/copyright" "$work/notices/$dep.txt"; done
for arch in $arches; do
  xcrun clang -arch "$arch" -DDAVE_STATIC -I"$work/include" -c "$root/native/DaveSupportedBuild/smoke.c" -o "$work/smoke-$arch.o"
  xcrun clang++ -arch "$arch" "$work/smoke-$arch.o" "$work/lib-$arch/libPaneCordDaveDependencies.a" -o "$work/smoke-$arch"
  if [[ "$arch" == "$host_arch" ]]; then
    "$work/smoke-$arch"
  fi
done
