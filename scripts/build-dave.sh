#!/bin/bash
# Compatibility entry point; the standalone package now uses the supported build.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
exec "$root/scripts/build-dave-supported.sh" "$@"
