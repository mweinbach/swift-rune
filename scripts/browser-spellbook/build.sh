#!/usr/bin/env bash
# Compatibility entry point for regenerating the bundled browser resource.
set -euo pipefail
exec "$(dirname "$0")/../build-spell-wasm.sh" "$@"
