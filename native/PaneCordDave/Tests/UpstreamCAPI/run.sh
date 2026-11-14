#!/bin/bash
# Reproduce libdave's unmodified MIT-licensed C API tests at the pinned revision.
# See ../../THIRD_PARTY_NOTICES and docs/dave-two-peer.md for provenance.
set -euo pipefail
root="$(cd "$(dirname "$0")/../../../.." && pwd)"
build="${PANECORD_DAVE_BUILD_DIR:-$root/build/dave-supported}"
src="$build/source"
expected=b5463c443df74db75a713c775b09a847621e6d62
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[[ "${SDKROOT:-}" == "$sdk" ]] || { echo "Set SDKROOT=$sdk" >&2; exit 1; }
[[ "$(git -C "$src" rev-parse HEAD)" == "$expected" ]] || { echo 'Unexpected libdave revision' >&2; exit 1; }
git -C "$src" diff --quiet HEAD -- cpp/test/external_sender.cpp cpp/test/external_sender.h cpp/test/capi cpp/includes/dave/dave.h || { echo 'Upstream test sources have local modifications' >&2; exit 1; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/panecord-capi.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
include="$build/cmake/vcpkg_installed/arm64-osx/include"
common=(-DDAVE_STATIC -I "$src/cpp/includes")
cpp=("${common[@]}" -DWITH_OPENSSL3 -std=c++17 -I "$src/cpp/src" -I "$include" -I "$include/mlspp")
clang++ "${cpp[@]}" -c "$src/cpp/test/external_sender.cpp" -o "$tmp/external_sender.o"
clang++ "${cpp[@]}" -c "$src/cpp/test/capi/external_sender_wrapper.cpp" -o "$tmp/wrapper.o"
clang "${common[@]}" -c "$src/cpp/test/capi/basic_tests.c" -o "$tmp/basic.o"
clang "${common[@]}" -c "$src/cpp/test/capi/test_helpers.c" -o "$tmp/helpers.o"
clang++ "$tmp/external_sender.o" "$tmp/wrapper.o" "$tmp/basic.o" "$tmp/helpers.o" "$build/lib/libPaneCordDaveDependencies.a" -o "$tmp/capi_test"
# Upstream logging can contain MLS data; do not print or retain its output.
if "$tmp/capi_test" > "$tmp/output" 2>&1; then
    tail -n 4 "$tmp/output"
else
    echo 'Upstream C API suite failed; output suppressed because it may contain MLS data.' >&2
    exit 1
fi
