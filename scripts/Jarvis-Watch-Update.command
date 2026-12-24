#!/bin/bash
# Update only the companion from the verified, locally signed iPhone build.
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 -B "$PWD/scripts/Jarvis-Mobile-Install.command" --watch
