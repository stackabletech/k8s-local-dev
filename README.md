# Kubernetes Local Testing Environment

This repo contains a bunch of scripts to bring up a local Kubernetes environment (using [k3d](https://k3d.io/), which itself is a wrapper to bring up [k3s](https://k3s.io/) clusters) and a [Zot](https://zotregistry.dev/) image registry serving as a transparent pull-through cache.

## Prerequisites

* You need to have [k3d](https://k3d.io)
* You need to have Docker Compose

## Quick Start

> [!NOTE]
> These scripts can be invoked from any directory.
> Take note of the k3d config path emitted from the start script.

1. Start the Zot registry:
   ```bash
   ./registry-start.sh
   ```
2. Create the k3d cluster:
   ```bash
   # k3d cluster create --config k3d-config.yaml [NAME]
   k3d cluster create --config k3d-config.yaml test-cluster
   ```

## Registry Cache

The Zot registry caches images from:
- Docker Hub (`docker.io`) → `/mirror/docker-io`
- Stackable registry (`oci.stackable.tech`) → `/mirror/stackable`
- Old Stackable registry (`docker.stackable.tech`) → `/mirror/stackable`
- Quay.io (`quay.io`) → `/mirror/quay`

The mirror serves the same manifest digests as upstream, so images pinned by `@sha256` work through it. That relies on `preserveDigest` plus `compat` in `config/zot-config.yaml`; turning either off makes zot rewrite manifests and change their digests, and switching it means wiping the cache.

The first pull of a large image usually times out after 60 seconds, because zot syncs it before answering and that exceeds its HTTP write timeout. The sync finishes in the background, so the retry succeeds. In a cluster this shows up as an `ImagePullBackOff` that clears on its own.

Features:
- On-demand image synchronization
- Garbage collection (24h intervals): It should clean up any mirrored images that have not been pulled in 30 days
- Web UI available at http://localhost:5000
- Prometheus metrics at http://localhost:5000/metrics

## K3d/K3s

k3s is configured in a way that it will _not_ fall back to any default repository if it can't reach zot.

- **LoadBalancer HTTP**: http://localhost:8080
- **LoadBalancer HTTPS**: https://localhost:8443

## Testing

Test the setup with sample deployments:
```bash
kubectl run nginx-test --image=nginx:alpine
kubectl run redis-test --image=redis:alpine
```

These images should now appear in the Zot Web UI.

## Management Scripts

- `registry-start.sh`: Start registry services
- `registry-stop.sh`: Stop registry services
- `registry-logs.sh`: View (tail) registry logs
- `registry-cleanup.sh`: Clean up registry data (including the volume with the mirrored images)
- `fix-dns.sh`: Repair `host.k3d.internal` resolution after a reboot (see [below](#hostk3dinternal-not-resolving))

## Push local images

zot only supports OCI manifests and they are incompatible with what a `docker build` produces by default.

You'll need to use a tool like [skopeo](https://github.com/containers/skopeo) to copy the images to zot.
                            
This will copy an image from your local docker daemon to the zot registry
```
 skopeo --insecure-policy copy --dest-tls-verify=false --format=oci docker-daemon:oci.stackable.tech/sdp/nifi:2.4.0-stackable0.0.0-dev docker://localhost:5000/sdp/nifi:2.4.0-stackable0.0.0-dev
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
