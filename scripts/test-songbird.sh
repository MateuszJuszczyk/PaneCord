#!/usr/bin/env bash
# The vendored driver is excluded from the workspace. Require the actual
# PaneCord packet tests, even when a renamed filter would exit successfully.
set -euo pipefail
cd "$(dirname "$0")/../core/vendor/songbird"
report="$(mktemp)"
trap 'rm -f "$report"' EXIT
if ! cargo test --locked --lib --no-default-features \
    --features driver,gateway,receive,rustls,tungstenite,panecord-require-dave \
    -- panecord_tests soundshare_tests driver::camera::tests \
    driver::tasks::udp_rx::ssrc_state::tests driver::tasks::message::udp_rx::tests >"$report" 2>&1; then
  # Do not publish raw MLS fixtures or packet dumps from a failing test.
  grep -E '^error(\[|:)|^test .* FAILED$|^test result:' "$report" >&2 || true
  exit 1
fi
for name in actual_packet_builder_suppresses_missing_unready_and_zero_dave \
            local_peers_play_voice_and_screen_through_udp_receiver \
            playout_survives_sequence_wrap_and_conceals_only_real_losses \
            playout_decodes_only_the_opus_payload_and_carries_its_sender \
            rebind_preserves_only_the_current_audio_source \
            epoch_gap_suppresses_microphone_and_screen_audio_until_ready_again \
            epoch_gap_suppresses_camera_sends_and_screen_audio_queue \
            a_group_gap_clears_the_old_privacy_code_immediately; do
  grep -E "^test .*::${name} \.\.\. ok$" "$report" || {
    echo "Expected driver test did not pass: $name" >&2
    exit 1
  }
done
grep '^test result:' "$report"
