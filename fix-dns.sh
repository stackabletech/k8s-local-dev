#!/usr/bin/env -S bash -euo pipefail

# Fix host.k3d.internal resolution in a k3d cluster.
#
# k3d writes host.k3d.internal into the nodes' /etc/hosts and into the
# NodeHosts key of the coredns ConfigMap when a cluster is created or started.
# k3s owns NodeHosts though and rebuilds it from the actual node list, so the
# host.k3d.internal record gets dropped again. The /etc/hosts entry survives but
# keeps pointing at whatever the docker gateway was at create time, which
# changes across reboots and docker daemon restarts.
#
# Result: image pulls through the registry mirror fail, because containerd
# resolves host.k3d.internal via the node's /etc/hosts.
#
# This script rewrites the /etc/hosts entry on every node and puts the record
# into the coredns-custom ConfigMap, which k3s imports but does not manage.
#
# See: https://github.com/k3d-io/k3d/issues/1221
#      https://github.com/k3d-io/k3d/issues/926
#
# Usage:
#   ./fix-dns.sh <cluster-name>
#   ./fix-dns.sh -n <cluster-name>   # dry-run

set -euo pipefail

log() { printf '[%s] %s\n' "$(date +%T)" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }

DRY_RUN=false
if [[ "${1:-}" == "-n" ]]; then
    DRY_RUN=true
    shift
fi

CLUSTER_NAME="${1:-}"
[[ -n "$CLUSTER_NAME" ]] || die "Usage: $0 [-n] <cluster-name>"

NETWORK="k3d-$CLUSTER_NAME"
# Without this kubectl would patch whichever cluster the current context points at.
KUBECTL=(kubectl --context "k3d-$CLUSTER_NAME")

# Only server and agent nodes matter: that is where kubelet and containerd run.
# Roles are filtered here rather than with two --filter flags, because docker
# ANDs repeated label filters and no container has both roles.
mapfile -t NODES < <(docker ps \
    --filter "label=k3d.cluster=$CLUSTER_NAME" \
    --format '{{.Label "k3d.role"}} {{.Names}}' \
    | awk '$1 == "server" || $1 == "agent" { print $2 }')

[[ ${#NODES[@]} -gt 0 ]] || die "No running server/agent nodes for k3d cluster '$CLUSTER_NAME'"

# Read the gateway of the cluster network specifically. Indexing the network by
# name matters: a node attached to more than one network would otherwise
# concatenate several gateway addresses into one garbage string.
GATEWAY_IP="$(docker inspect "${NODES[0]}" \
    -f "{{with index .NetworkSettings.Networks \"$NETWORK\"}}{{.Gateway}}{{end}}")"

[[ -n "$GATEWAY_IP" ]] || die "Could not read gateway of network '$NETWORK' from '${NODES[0]}'"

log "Cluster '$CLUSTER_NAME' on network '$NETWORK', gateway $GATEWAY_IP"
log "Nodes: ${NODES[*]}"

# Delete any existing record before appending. Appending alone is not enough:
# a stale entry earlier in the file wins, so the pull keeps failing.
HOSTS_CMD="grep -v '[[:space:]]host\.k3d\.internal\$' /etc/hosts > /tmp/hosts.new \
  && echo '$GATEWAY_IP host.k3d.internal' >> /tmp/hosts.new \
  && cat /tmp/hosts.new > /etc/hosts \
  && rm -f /tmp/hosts.new"

COREDNS_CUSTOM="apiVersion: v1
kind: ConfigMap
metadata:
  name: coredns-custom
  namespace: kube-system
data:
  k3d-host.server: |
    k3d.internal {
      hosts {
          $GATEWAY_IP host.k3d.internal
          ttl 60
          fallthrough
      }
      forward . /etc/resolv.conf
    }
"

if $DRY_RUN; then
    log "=== DRY-RUN, no changes ==="
    for node in "${NODES[@]}"; do
        echo "  docker exec $node sh -c \"<rewrite /etc/hosts to $GATEWAY_IP>\""
    done
    echo "--- coredns-custom ConfigMap ---"
    echo "$COREDNS_CUSTOM"
    echo "  ${KUBECTL[*]} -n kube-system rollout restart deployment coredns"
    exit 0
fi

log "Rewriting /etc/hosts on nodes..."
for node in "${NODES[@]}"; do
    docker exec "$node" sh -c "$HOSTS_CMD"
    log "  $node -> $(docker exec "$node" grep 'host.k3d.internal' /etc/hosts)"
done

log "Applying coredns-custom ConfigMap..."
printf '%s' "$COREDNS_CUSTOM" | "${KUBECTL[@]}" apply -f -

log "Restarting CoreDNS..."
"${KUBECTL[@]}" -n kube-system rollout restart deployment coredns
"${KUBECTL[@]}" -n kube-system rollout status deployment coredns --timeout=120s

log "Done. host.k3d.internal -> $GATEWAY_IP"
