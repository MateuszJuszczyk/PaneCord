#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/swiftw --version
sw_vers
# time -l reports peak RSS of the SwiftPM command/test process tree, not app RSS.
PANECORD_PERF_BASELINE=1 /usr/bin/time -l ./scripts/swiftw test --package-path app --filter PerformanceBaselineTests
