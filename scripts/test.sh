#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
bin="$(swift build --show-bin-path)"
JIAVIS_CHECK_HELPER="$bin/jiavis" "$bin/IslandChecks"
"$bin/jiavis-island" --self-check
if command -v node >/dev/null; then
    node Tests/opencode.mjs
else
    echo 'OpenCode adapter checks require Node.js. Skipped.' >&2
fi
