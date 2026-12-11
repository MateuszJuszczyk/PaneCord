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
  "$root/scripts/build-opus.sh" --if-needed
  export OPUS_LIB_DIR="$root/build/opus-native/install"
  export OPUS_NO_PKG=1
fi
export OPUS_STATIC=1
cd "$root/core"
core_build_target="${CARGO_TARGET_DIR:-target}"
# Keep dependency source locations in panic messages useful without embedding
# the builder's home directory. Cargo separates encoded flags with ASCII US.
(
  if [[ -z "${CARGO_ENCODED_RUSTFLAGS:-}" && -n "${RUSTFLAGS:-}" ]]; then
    read -r -a flags <<< "$RUSTFLAGS"
    CARGO_ENCODED_RUSTFLAGS="$(IFS=$'\x1f'; echo "${flags[*]}")"
  fi
  cargo_home="${CARGO_HOME:-$HOME/.cargo}"
  mkdir -p "$core_build_target"
  target_path="$(cd "$core_build_target" && pwd -P)"
  # Vendored C++ sources are compiled inside Cargo's output tree. Clang
  # expands __FILE__ independently of Rust's source-path remapping.
  export CXXFLAGS="${CXXFLAGS:+$CXXFLAGS }-ffile-prefix-map=$target_path=/cargo-target"
  flags=("--remap-path-prefix=$cargo_home=/cargo" "--remap-path-prefix=$target_path=/cargo-target")
  export CARGO_ENCODED_RUSTFLAGS="${CARGO_ENCODED_RUSTFLAGS:+$CARGO_ENCODED_RUSTFLAGS$'\x1f'}$(IFS=$'\x1f'; echo "${flags[*]}")"
  cargo rustc --locked -p pc-ffi --release --lib --crate-type=staticlib
)
cargo run --locked -p uniffi-bindgen -- "$core_build_target/release/libpc_ffi.a" "$tmp" --swift-sources --headers --modulemap --module-name PaneCordFFI --modulemap-filename module.modulemap
mkdir -p "$root/app/PaneCordCore/Sources/PaneCordFFI/include" "$root/app/PaneCordCore/Sources/PaneCordCore/Generated" "$root/app/PaneCordCore/lib"
# Leave identical headers alone. Touching a header during an unrelated SwiftPM
# build invalidates its Clang module even when the generated ABI is unchanged.
install_if_changed() {
  local source="$1" destination="$2" staged
  if cmp -s "$source" "$destination"; then return 0; fi
  staged="$(mktemp "${destination}.XXXXXX")"
  if ! cp "$source" "$staged" || ! chmod 644 "$staged" || ! mv -f "$staged" "$destination"; then
    rm -f "$staged"
    return 1
  fi
}
sed -i '' 's/pc_ffiFFI/PaneCordFFI/g' "$tmp/pc_ffi.swift"
for header in pc_ffiFFI.h module.modulemap; do
  install_if_changed "$tmp/$header" "$root/app/PaneCordCore/Sources/PaneCordFFI/include/$header"
done
install_if_changed "$tmp/pc_ffi.swift" "$root/app/PaneCordCore/Sources/PaneCordCore/Generated/pc_ffi.swift"
install_if_changed "$core_build_target/release/libpc_ffi.a" "$root/app/PaneCordCore/lib/libpc_ffi.a"
