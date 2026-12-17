#!/usr/bin/env -S bash -euo pipefail

# Run from the directory that the script is in
cd "$(dirname "$0")"

echo "Showing Zot Registry Cache logs..."
docker compose logs --tail=100 -f zot-cache
