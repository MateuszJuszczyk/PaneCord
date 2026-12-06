#!/usr/bin/env python3
"""Packs Twemoji's 72x72 PNGs into app/Sources/PaneCordKit/Resources/Twemoji.pack.

Discord renders Unicode emoji with Twemoji, so PaneCord ships the same artwork instead of
the system's Apple emoji. One packed file keeps the bundle to a single resource.

Format: little-endian UInt32 index length, a JSON index {codepoints: [offset, length]},
then the PNG bytes. Offsets count from the end of the index.

Graphics: Twemoji by Twitter and contributors (jdecked/twemoji), CC-BY 4.0.
"""
import json, struct, sys, urllib.request
from concurrent.futures import ThreadPoolExecutor

VERSION = "15.1.0"
BASE = f"https://cdn.jsdelivr.net/gh/jdecked/twemoji@{VERSION}"
OUT = "app/Sources/PaneCordKit/Resources/Twemoji.pack"

listing = json.load(urllib.request.urlopen(f"https://data.jsdelivr.com/v1/packages/gh/jdecked/twemoji@{VERSION}?structure=flat"))
names = sorted(f["name"] for f in listing["files"] if f["name"].startswith("/assets/72x72/") and f["name"].endswith(".png"))

def fetch(name):
    with urllib.request.urlopen(BASE + name) as response:
        return name.rsplit("/", 1)[1][:-4], response.read()

with ThreadPoolExecutor(16) as pool:
    images = list(pool.map(fetch, names))

index, blob = {}, bytearray()
for key, data in images:
    index[key] = [len(blob), len(data)]
    blob += data
header = json.dumps(index, separators=(",", ":"), sort_keys=True).encode()
with open(OUT, "wb") as out:
    out.write(struct.pack("<I", len(header)) + header + blob)
print(f"{len(images)} emoji, {len(header) + len(blob) + 4} bytes -> {OUT}", file=sys.stderr)
