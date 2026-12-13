#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
swift run --package-path "$here" AudioAllocationProbe
swift run --package-path "$here" SecretReleaseProbe
swift run --package-path "$here" MemoryUsageProbe
