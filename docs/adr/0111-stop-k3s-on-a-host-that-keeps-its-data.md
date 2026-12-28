# ADR-0111: Stop k3s on a host that keeps its data

**Status:** Accepted
**Date:** 2026-12-26
**Applies to:** `modules/nixos/virtualisation/k3s/`, `modules/nixos/virtualisation/longhorn-prereqs/`, hosts that were k3s servers and run other services

## Context

The k3s servers also run services of their own, in Podman, Docker and plain
units. Turning `k3s.enable` off on such a host is not enough:

- `k3s.service` ends without its containers. Their processes, mounts,
  namespaces, `cni0`, `flannel.1` and more than two thousand packet filter
  rules stay until the next reboot, beside the services that go on.
- kube-proxy lets other machines address the host's loopback, and blocks that
  again with a rule of its own. Removing only the rules opens it.
- The kubelet sets `kernel.panic` while it runs, and the k3s module sets the
  reboot watchdog.
- Containers that serve an attached volume end with k3s. What is still in
  memory for that volume is lost.
- The self-fence agent ([ADR-0082](0082-fence-release-on-peer-evidence.md))
  reboots a server that has had no healthy cluster around it for a minute or
  two. When the servers are stopped one after another, that is every server
  still running once the majority is gone.

The `k3s-killall.sh` of the package is made for a host with nothing else on it.
It saves and restores the whole filter table, which drops a rule another
program adds meanwhile, and it force-unmounts and deletes below the mount
points.

## Decision

`k3s.stopped.enable` is the state of a former k3s node. It needs
`k3s.enable = false` and, with `k8sRole = null` in `inventory.nix`, replaces the
node's role. In that state:

- A check before the switch refuses it while a Longhorn volume is mounted or
  attached, or while the self-fence agent runs.
- `k3s-remove-leftovers.service` runs once after the firewall. It closes the
  loopback first, ends the containers of k3s, and removes its mounts,
  namespaces, interfaces, rules and sets by the names k3s gives them. Each
  table is changed in one transaction that names nothing else. It never deletes
  a file, and fails when something stays.
- The panic settings and the reboot watchdog keep the values the node had.
- The host settings of the node (`nodeIp`, `serverAddr`, `tlsSans`), its volume
  mounts, `/var/lib/rancher` and the Longhorn directories stay.

Setting the role and `k3s.enable` back, without `k3s.stopped`, brings the node
back with its data.

The check sees only its own host. The order for a whole cluster is therefore:

1. Detach the volumes on every server. No `/dev/longhorn/` device may be left in
   `/proc/mounts`, and no session in `/sys/class/iscsi_session`.
2. Stop `node-self-fence` on every server, while all of them are up.
3. Only then stop k3s, one server after another. Until the last one is done, no
   server is rebooted or deployed otherwise, since that starts its agent again.

To start the cluster again, set `k3s.selfFence.enable = false` on every server
first. A member that waits longer than about 150 seconds for a majority would
otherwise reboot itself. Turn the agent on again once all members are ready.

The first start is a recovery by hand: no member can wait for peers that are
all stopped. The deployments after it have to wait for the cluster again: each
member's peers, `/readyz` and its node's `Ready`, as
[ADR-0017](0017-k3s-cluster-topology.md) describes. That gate and the
Kubernetes fields of the nixfleet inventory were removed on 2026-12-28, and
nixfleet handles nodes only up to 0.38.0. The check
`nix-deploy-inventory-contract` fails while a host has a `k8sRole`, so the
change that sets a role again also has to bring the gate back.

nux, nex and xev are in this state since 2026-12-26. The LAN cache for container
images ran in the cluster, so the CI runners pull from Docker Hub directly.

## Consequences

- Stopping the cluster needs no reboot of a host that serves something else.
  The next reboot is still the proof that the host starts without k3s.
- The flake checks for k3s evaluate the servers with the cluster on and off,
  whichever they are configured for.
- `k3s-stopped-vm` stops and starts a real k3s beside a Podman container and
  checks that the container, its published port and its way out never fail.
- Deleting the data is a separate decision.
