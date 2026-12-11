#!/usr/bin/env bash
# Full local driver suite. Use synthetic media at the filenames expected by
# upstream tests, only in a disposable working directory, never in the vendor tree.
set -euo pipefail
cd "$(dirname "$0")/../core/vendor/songbird"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
for tool in ffmpeg ffprobe python3; do
  command -v "$tool" >/dev/null || { echo "Missing test dependency: $tool" >&2; exit 1; }
done
cargo test --locked --no-run --message-format=json --lib --no-default-features \
  --features driver,gateway,receive,rustls,tungstenite,panecord-require-dave > "$work/build.jsonl"
exe="$(python3 - "$work/build.jsonl" <<'PY'
import json, sys
with open(sys.argv[1]) as log:
    artifacts = [json.loads(line) for line in log]
tests = [a["executable"] for a in artifacts if a.get("executable") and a["target"]["name"] == "songbird"]
if len(tests) != 1:
    raise SystemExit("Expected one Songbird test executable")
print(tests[0])
PY
)"
mkdir "$work/resources"
# The seek callback test needs 500 ms. The bundled tone lasts only 100 ms.
ffmpeg -nostdin -loglevel error -stream_loop 9 -i resources/loop.wav -c:a pcm_s16le "$work/resources/loop.wav"
cd "$work"
webm='resources/Cloudkicker - Making Will Mad.webm'
# Seek tests jump to the 30-second mark. Each Opus frame represents 20 ms.
ffmpeg -nostdin -loglevel error -f lavfi -i sine=frequency=440:sample_rate=48000:duration=35 \
  -ac 2 -c:a libopus -frame_duration 20 "$webm"
ffmpeg -nostdin -loglevel error -i "$webm" -map 0:a -c copy -f data packets.bin
ffprobe -loglevel error -select_streams a -show_entries packet=size -of csv=p=0 "$webm" > sizes
python3 - <<'PY'
import json, struct
header = json.dumps({"dca": {"version": 1, "tool": {"name": "PaneCord", "version": "1"}},
                     "opus": {"mode": "audio", "sample_rate": 48000, "frame_size": 960,
                              "vbr": True, "channels": 2}}).encode()
with open("resources/Cloudkicker - 2011 07.dca1", "wb") as out, open("packets.bin", "rb") as stream, open("sizes") as sizes:
    out.write(b"DCA1" + struct.pack("<I", len(header)) + header)
    for line in sizes:
        if not line.strip():
            continue
        size = int(line.split(",")[0])
        packet = stream.read(size)
        if len(packet) != size:
            raise SystemExit("Truncated Opus packet")
        out.write(struct.pack("<H", size) + packet)
    if stream.read(1):
        raise SystemExit("Unexpected trailing Opus data")
PY
ffmpeg -nostdin -loglevel error -f lavfi -i color=size=32x32:duration=1 -i resources/loop.wav \
  -map 0:v -map 1:a -c:v mpeg4 -c:a aac resources/ting-vid.mp4
# Upstream URL and downloader scenarios require external services.
"$exe" --skip input::sources::http:: --skip input::sources::ytdl::tests::ytdl_ \
  --skip tracks::state::tests::times_unchanged_while_not_ready
