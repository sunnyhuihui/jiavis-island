#!/bin/bash
# One click, existing devices only. No signing or installation.
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 -B "$PWD/scripts/Jarvis-Mobile-Install.command" --check
