# Kubernetes Local Testing Environment

This repo contains a bunch of scripts to bring up a local Kubernetes environment (using [k3d](https://k3d.io/), which itself is a wrapper to bring up [k3s](https://k3s.io/) clusters) and a [Zot](https://zotregistry.dev/) image registry serving as a transparent pull-through cache.

## Prerequisites

* You need to have [k3d](https://k3d.io)
* You need to have Docker Compose
* `curl` and `ss` (iproute2) for `cluster-create.sh`

## Quick Start

> [!NOTE]
> These scripts can be invoked from any directory.

```bash
./cluster-create.sh [NAME]   # NAME defaults to "test"
```

This starts the Zot registry if it isn't running and creates the cluster.
Run it again with another name for a second cluster.
Extra arguments go to `k3d cluster create`, e.g. `./cluster-create.sh big --agents 2`.

## Registry Cache

The Zot registry caches images from:
- Docker Hub (`docker.io`) → `/mirror/docker-io`
- Stackable registry (`oci.stackable.tech`) → `/mirror/stackable`
- Old Stackable registry (`docker.stackable.tech`) → `/mirror/stackable`
- Quay.io (`quay.io`) → `/mirror/quay`

The mirror serves the same manifest digests as upstream, so images pinned by `@sha256` work through it. That relies on `compat: ["docker2s2"]` in `config/zot-config.yaml`; without it zot skips Docker manifests on sync.

Images not yet in the cache are streamed to the client while zot syncs them (`stream: true`), so the first pull of a large image does not wait for the whole sync. `http.writeTimeout` caps how long a single blob download may take.
When more than `maxConcurrentStreams` blobs are streaming at once, zot answers further pulls only after the full sync, which is slower but still within `writeTimeout`.

Features:
- On-demand image synchronization
- Garbage collection (24h intervals): It should clean up any mirrored images that have not been pulled in 30 days
- Web UI available at http://localhost:5000
- Prometheus metrics at http://localhost:5000/metrics

## K3d/K3s

k3s is configured in a way that it will _not_ fall back to any default repository if it can't reach zot.

`cluster-create.sh` maps the load balancer to the first free pair of host ports from 8080/8443 upward and prints them.
`docker port k3d-<NAME>-serverlb` shows them again later.
Ports of stopped clusters count as taken.

## Testing

Test the setup with sample deployments:
```bash
kubectl run nginx-test --image=nginx:alpine
kubectl run redis-test --image=redis:alpine
```

These images should now appear in the Zot Web UI.

## Management Scripts

- `cluster-create.sh`: Create a k3d cluster, starting the registry if needed
- `registry-start.sh`: Start registry services
- `registry-stop.sh`: Stop registry services
- `registry-logs.sh`: View (tail) registry logs
- `registry-cleanup.sh`: Clean up registry data (including the volume with the mirrored images)
- `fix-dns.sh`: Repair `host.k3d.internal` resolution after a reboot (see [below](#hostk3dinternal-not-resolving))

## Push local images

Docker treats `localhost` registries as insecure by default, so a plain push works:

```bash
docker tag oci.stackable.tech/sdp/nifi:2.4.0-stackable0.0.0-dev localhost:5000/sdp/nifi:2.4.0-stackable0.0.0-dev
docker push localhost:5000/sdp/nifi:2.4.0-stackable0.0.0-dev
```

You can then reference those images using the `host.k3d.internal` URL:

```
host.k3d.internal:5000/sdp/nifi:2.4.0-stackable0.0.0-dev
```

## Help

### `host.k3d.internal` not resolving

Symptom: `ImagePullBackOff` everywhere, because the mirror can't be reached.

k3d writes `host.k3d.internal` in two places when a cluster is created or started, and both decay:

- the nodes' `/etc/hosts`, which survives but keeps pointing at the docker gateway from create time. That address changes across reboots and docker daemon restarts.
- the `NodeHosts` key of the `coredns` ConfigMap, which k3s owns and rebuilds from the actual node list, dropping the record.

Containerd resolves the mirror via the node's `/etc/hosts`, so the stale entry there is what breaks image pulls.

```bash
./fix-dns.sh <cluster-name>   # -n for a dry-run
```

The script rewrites the `/etc/hosts` entry on every node and writes the record to the `coredns-custom` ConfigMap, which k3s imports but does not manage, so it survives. Re-run it after a reboot.

Tracked upstream in [k3d#1221](https://github.com/k3d-io/k3d/issues/1221) and [k3d#926](https://github.com/k3d-io/k3d/issues/926), both still open.

### Pods don't come up

If none of the pods come up (eg: coredns), it is likely that the firewall is
preventing traffic from the k3s node to the docker network (so the kubelet cannot
pull via the mirror).

Example error event on the Pod:

```
failed to do request: Head "https://host.k3d.internal:5000/v2/mirror/docker-io/rancher/mirrored-pause/manifests/3.6?ns=docker.io": dial tcp 172.21.0.1:5000: i/o timeout
```

You might need to manage firewall rules yourself, but this could be a good
starting point (the IP comes from the error above):

```shell
sudo iptables -I INPUT -p tcp -d 172.21.0.1 --dport 5000 -j ACCEPT
```

### ImagePullBackOff

Usually this is the stale `host.k3d.internal` record after a hibernate or reboot.
Run `./fix-dns.sh <cluster-name>`, see [above](#hostk3dinternal-not-resolving).
Recreating the cluster also works but isn't necessary.
