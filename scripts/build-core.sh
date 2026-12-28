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
arches="${PANECORD_ARCHS:-arm64 x86_64}"
# Keep dependency source locations in panic messages useful without embedding
# the builder's home directory. Cargo separates encoded flags with ASCII US.
arches_flags=()
host_arch="$(uname -m)"
host_library=""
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
# libopus_sys probes `brew --prefix opus` and prepends Homebrew's archive,
# which is single-architecture and may be stale. Shadow that probe so the
# pinned universal archive in OPUS_LIB_DIR is the only Opus candidate.
real_brew="$(command -v brew || true)"
if [[ -n "$real_brew" ]]; then
  mkdir -p "$tmp/bin"
  {
    printf '%s\n' '#!/bin/sh'
    printf '%s\n' 'if [ "$#" -eq 2 ] && [ "$1" = "--prefix" ] && [ "$2" = "opus" ]; then exit 1; fi'
    printf 'exec %q "$@"\n' "$real_brew"
  } > "$tmp/bin/brew"
  chmod +x "$tmp/bin/brew"
  export PATH="$tmp/bin:$PATH"
fi
for arch in $arches; do
  case "$arch" in
    arm64) triple=aarch64-apple-darwin ;;
    x86_64) triple=x86_64-apple-darwin ;;
    *) echo "Unsupported architecture: $arch" >&2; exit 2 ;;
  esac
  rustup target list --installed | grep -qx "$triple" || { echo "Missing Rust target $triple; run: rustup target add $triple" >&2; exit 1; }
  cargo rustc --locked -p pc-ffi --release --target "$triple" --lib --crate-type=staticlib
  lib="$target_path/$triple/release/libpc_ffi.a"
  [[ -f "$lib" ]] || { echo "Missing built library: $lib" >&2; exit 1; }
  arches_flags+=("$lib")
  if [[ "$arch" == "$host_arch" ]]; then host_library="$lib"; fi
done
[[ -n "$host_library" ]] || host_library="${arches_flags[0]}"
cargo run --locked -p uniffi-bindgen -- "$host_library" "$tmp" --swift-sources --headers --modulemap --module-name PaneCordFFI --modulemap-filename module.modulemap
mkdir -p "$root/app/PaneCordCore/Sources/PaneCordFFI/include" "$root/app/PaneCordCore/Sources/PaneCordCore/Generated" "$root/app/PaneCordCore/lib"
sed -i '' 's/pc_ffiFFI/PaneCordFFI/g' "$tmp/pc_ffi.swift"
for header in pc_ffiFFI.h module.modulemap; do
  install_if_changed "$tmp/$header" "$root/app/PaneCordCore/Sources/PaneCordFFI/include/$header"
done
install_if_changed "$tmp/pc_ffi.swift" "$root/app/PaneCordCore/Sources/PaneCordCore/Generated/pc_ffi.swift"
if (( ${#arches_flags[@]} > 1 )); then
  xcrun lipo -create "${arches_flags[@]}" -output "$tmp/libpc_ffi.a"
  install_if_changed "$tmp/libpc_ffi.a" "$root/app/PaneCordCore/lib/libpc_ffi.a"
else
  install_if_changed "${arches_flags[0]}" "$root/app/PaneCordCore/lib/libpc_ffi.a"
fi
