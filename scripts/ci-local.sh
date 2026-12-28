#!/usr/bin/env bash
# Run before every push. Public GitHub Actions jobs call this same script.
# Usage: scripts/ci-local.sh            (APP_TEST_TIMEOUT=seconds overrides the 900 s app test limit)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
swiftw="$root/scripts/swiftw"
start=$SECONDS

step() { printf '\n==> %s\n' "$*"; }

# Runs a command in its own process group and kills the whole group after a limit, so a hung
# test (and the helpers swift test spawns) can't wedge the run.
with_timeout() {
  local limit=$1; shift
  set -m
  "$@" &
  local pid=$!
  set +m
  ( sleep "$limit"; echo "!! timed out after ${limit}s: $*" >&2; kill -TERM -"$pid" 2>/dev/null; sleep 5; kill -KILL -"$pid" 2>/dev/null ) &
  local watchdog=$!
  local status=0
  wait "$pid" || status=$?
  kill "$watchdog" 2>/dev/null || true
  wait "$watchdog" 2>/dev/null || true
  return "$status"
}

step "core: cargo fmt --check"
(cd "$root/core" && cargo fmt --check)
step "core: cargo clippy"
(cd "$root/core" && cargo clippy --all-targets --all-features -- -D warnings)
step "core: cargo test"
(cd "$root/core" && with_timeout 900 cargo test --all-features)

step "Songbird: PaneCord media and DAVE"
with_timeout 900 "$root/scripts/test-songbird.sh"

step "scripts: version resolution"
"$root/scripts/test-resolve-version.sh"

step "swift toolchain"
"$swiftw" --version
step "build-core.sh"
"$root/scripts/build-core.sh"
step "PaneCordCore: build + test"
(cd "$root/app/PaneCordCore" && "$swiftw" build && with_timeout 600 "$swiftw" test)

step "app: build"
"$swiftw" build --package-path "$root/app"
"$swiftw" build --package-path "$root/app" --build-tests
step "app: test"
pcm_dir="$(mktemp -d)"
bundle_dir="$(mktemp -d)"
trap 'rm -rf "$pcm_dir" "$bundle_dir"' EXIT
export PANECORD_TEST_PCM_DIR="$pcm_dir"
# GitHub's small runners cannot keep up with every suite at once, and tests that wait on real
# time then fail at random. Run them one at a time there.
parallel=--parallel
if [[ -n "${CI:-}" ]]; then parallel=--no-parallel; fi
with_timeout "${APP_TEST_TIMEOUT:-900}" "$swiftw" test --package-path "$root/app" "$parallel"

step "Swift capture to Songbird: four PCM formats"
for rate in 44100 48000; do
  for channels in 1 2; do
    test -s "$pcm_dir/$rate-$channels.pcm"
  done
done
(cd "$root/core" && with_timeout 120 cargo test --all-features -p pc-voice --lib songbird_decodes_the_microphone_input)

step "VideoToolbox to DAVE and back: two H.264 resolutions"
with_timeout 180 "$root/scripts/test-video-roundtrip.sh" --skip-build

step "app: universal bundle"
PANECORD_REGISTER_APP=0 "$root/scripts/bundle-app.sh" debug "$bundle_dir"
lipo "$bundle_dir/PaneCord.app/Contents/MacOS/PaneCord" -verify_arch arm64 x86_64

printf '\nci-local: PASS in %ss\n' "$((SECONDS - start))"
