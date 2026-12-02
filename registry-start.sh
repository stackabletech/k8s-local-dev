#!/usr/bin/env -S bash -euo pipefail

# Run from the directory that the script is in
SCRIPT_DIR="$(dirname "$0")"
cd "$SCRIPT_DIR"

echo "Starting Zot Registry Cache..."
docker compose up -d

cat <<EOF
Zot Registry Cache started!
Registry UI:  http://localhost:5000
Health check: http://localhost:5000/v2/
Metrics:      http://localhost:5000/metrics


To create a k3d cluster, run:
$SCRIPT_DIR/cluster-create.sh [cluster-name]
EOF
