#!/usr/bin/env bash
set -euo pipefail
# Keep Rust and bundled C dependencies compatible with the app minimum.
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-26.0}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# Share the checksum-pinned static Opus archive with the native audio package.
# This keeps the bundled app independent of Homebrew dylibs.
if [[ -z "${OPUS_LIB_DIR:-}" && -z "${LIBOPUS_LIB_DIR:-}" ]]; then
  if [[ ! -f "$root/build/opus-native/install/lib/libopus.a" ]]; then
    "$root/scripts/build-opus.sh"
  fi
  export OPUS_LIB_DIR="$root/build/opus-native/install"
  export OPUS_NO_PKG=1
fi
export OPUS_STATIC=1
cd "$root/core"
core_build_target="${CARGO_TARGET_DIR:-target}"
cargo rustc -p pc-ffi --release --lib --crate-type=staticlib
cargo run -p uniffi-bindgen -- "$core_build_target/release/libpc_ffi.a" "$tmp" --swift-sources --headers --modulemap --module-name PaneCordFFI --modulemap-filename module.modulemap
mkdir -p "$root/app/PaneCordCore/Sources/PaneCordFFI/include" "$root/app/PaneCordCore/Sources/PaneCordCore/Generated" "$root/app/PaneCordCore/lib"
cp "$tmp/pc_ffiFFI.h" "$tmp/module.modulemap" "$root/app/PaneCordCore/Sources/PaneCordFFI/include/"
sed -i '' 's/pc_ffiFFI/PaneCordFFI/g' "$tmp/pc_ffi.swift"
cp "$tmp/pc_ffi.swift" "$root/app/PaneCordCore/Sources/PaneCordCore/Generated/"
cp "$core_build_target/release/libpc_ffi.a" "$root/app/PaneCordCore/lib/"
