#!/usr/bin/env -S bash -euo pipefail

# Create a k3d cluster behind the Zot cache, with the load balancer's HTTP and
# HTTPS ports mapped to the first free pair of host ports from 8080/8443 upward.
#
# Usage:
#   ./cluster-create.sh [cluster-name] [extra k3d args...]

cd "$(dirname "$0")"

CLUSTER_NAME="test"
if [[ $# -gt 0 && "$1" != -* ]]; then
    CLUSTER_NAME="$1"
    shift
fi

if [[ -z "$(docker ps -q --filter name=^zot-cache$ --filter status=running)" ]]; then
    ./registry-start.sh >/dev/null
    echo "Started Zot registry cache"
fi

# k3s has no fallback registry, so system pods of a cluster created before zot
# answers start out in ImagePullBackOff.
for attempt in {1..60}; do
    curl -fsS -o /dev/null http://localhost:5000/v2/ 2>/dev/null && break
    [[ $attempt -lt 60 ]] || { echo "Zot does not answer on http://localhost:5000/v2/" >&2; exit 1; }
    sleep 1
done

# Host ports bound by any container, stopped ones included: a stopped cluster
# still owns its ports and fails to start again once another one took them.
DOCKER_PORTS="$(docker ps -aq | xargs -r docker inspect \
    -f '{{range .HostConfig.PortBindings}}{{range .}}{{println .HostPort}}{{end}}{{end}}')"

port_in_use() {
    [[ -n "$(ss -Hltn "sport = :$1")" ]] || grep -qx "$1" <<<"$DOCKER_PORTS"
}

offset=0
until ! port_in_use $((8080 + offset)) && ! port_in_use $((8443 + offset)); do
    offset=$((offset + 1))
    [[ $offset -lt 100 ]] || { echo "No free port pair between 8080 and 8179" >&2; exit 1; }
done
HTTP_PORT=$((8080 + offset))
HTTPS_PORT=$((8443 + offset))

k3d cluster create --config k3d-config.yaml \
    -p "$HTTP_PORT:80@loadbalancer" \
    -p "$HTTPS_PORT:443@loadbalancer" \
    "$@" "$CLUSTER_NAME"

cat <<EOF

Cluster '$CLUSTER_NAME' is ready, kubectl context k3d-$CLUSTER_NAME.
Ingress HTTP:  http://localhost:$HTTP_PORT
Ingress HTTPS: https://localhost:$HTTPS_PORT
EOF
