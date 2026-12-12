#!/usr/bin/env bash
# Two synthetic H.264 frames travel from VideoToolbox through pc-voice and back.
# Use a private, disposable directory and verify that each filtered test ran.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export PANECORD_TEST_VIDEO_DIR="$work"
export CARGO_NET_OFFLINE=true PANECORD_NETWORK_TESTS=0
filter=aResolutionChangeUnderTheSameCodecRebuildsTheSession
# Standalone runs build the tests. CI has just run the full app suite, so
# reuse that same executable for both halves of the video round trip.
if (( $# > 1 )) || [[ $# == 1 && "$1" != --skip-build ]]; then
    echo "Usage: $0 [--skip-build]" >&2
    exit 2
fi
PANECORD_TEST_VIDEO_RECEIVE=0 "$root/scripts/swiftw" test --package-path "$root/app" "$@" --filter "$filter"
for size in 320x240 640x360; do test -s "$work/sent-$size.h264"; done
(cd "$root/core" && cargo test --locked --all-features -p pc-voice --lib -- \
    --ignored --exact camera::tests::videotoolbox_frames_survive_dave_and_rtp)
for size in 320x240 640x360; do test -s "$work/received-$size.h264"; done
PANECORD_TEST_VIDEO_RECEIVE=1 "$root/scripts/swiftw" test --package-path "$root/app" --skip-build --filter "$filter"
test -s "$work/decoded"
