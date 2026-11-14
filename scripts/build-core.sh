#!/usr/bin/env bash
set -euo pipefail
# Keep Rust and bundled C dependencies compatible with the app minimum.
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-26.0}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$root/core"
core_build_target="${CARGO_TARGET_DIR:-target}"
cargo build -p pc-ffi --release
cargo run -p uniffi-bindgen -- "$core_build_target/release/libpc_ffi.a" "$tmp" --swift-sources --headers --modulemap --module-name PaneCordFFI --modulemap-filename module.modulemap
mkdir -p "$root/app/PaneCordCore/Sources/PaneCordFFI/include" "$root/app/PaneCordCore/Sources/PaneCordCore/Generated" "$root/app/PaneCordCore/lib"
cp "$tmp/pc_ffiFFI.h" "$tmp/module.modulemap" "$root/app/PaneCordCore/Sources/PaneCordFFI/include/"
sed -i '' 's/pc_ffiFFI/PaneCordFFI/g' "$tmp/pc_ffi.swift"
cp "$tmp/pc_ffi.swift" "$root/app/PaneCordCore/Sources/PaneCordCore/Generated/"
cp "$core_build_target/release/libpc_ffi.a" "$root/app/PaneCordCore/lib/"
