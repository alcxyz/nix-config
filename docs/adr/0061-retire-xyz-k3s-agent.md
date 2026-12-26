# ADR-0061: Retire the xyz k3s agent

**Status:** Accepted

**Date:** 2026-08-26

**Amended:** 2026-12-26

**History:** [replaced text](archive/0061-retire-xyz-k3s-agent-history.md)

**Supersedes:** [ADR-0057](archive/0057-kubernetes-managed-protected-browser-mobility.md)
(two-worker Wolf browser placement with `xyz` as preferred worker and fallback)

**Applies to:** `hosts/xyz`, `hosts/xev`, public and protected browser
placement

## Context

`xyz` joined k3s as a tainted, agent-only GPU worker to provide fallback
capacity for protected browser workloads. It did not participate in the control
plane or hold persistent cluster-storage replicas.

Maintaining that fallback nevertheless required the full worker, storage-client,
GPU, networking, qualification, and browser runtime surface on an interactive
workstation. The operational coupling and background activity outweighed the
availability benefit.

Detailed node labels, runtime mounts, image aliases, storage paths, backup
topology, and removal or recovery procedures are private in accordance with
[nix-secrets ADR-0003](https://git.alc.xyz/alcxyz/nix-secrets/src/branch/dev/docs/adr/0003-public-nix-config-redaction.md).

## Decision

Retire `xyz` from k3s. Run the browsers on one explicitly qualified GPU host,
`xev`, accepting that host as a single availability boundary. The home cluster
itself was stopped on 2026-12-26
([ADR-0111](0111-stop-k3s-on-a-host-that-keeps-its-data.md)).

### Browser placement on xev

Run the public and protected Wolf coordinators as two native services of `xev`,
`docker-wolf.service` and `docker-wolf-protected.service`, from
`services.wolf-streaming` with `protectedProfile.isolateBackend = true`. Each
keeps its own identity, state directory, runtime directory, Moonlight ports and
pairings, as [ADR-0056](0056-containerized-remote-browser-streaming.md)
requires. The public one has Moonlight's standard ports, and the protected one
the same moved by `portOffset`.

Clients reach both at `xev`'s own address. The six ports of each coordinator
lie in the kernel's ephemeral range, so the module reserves them.

The definition of the protected profile is private. Without it the host runs
only the public browser.

Both coordinators share one physical GPU without partitioning. A
deployment that only changes a coordinator's own definition does not restart
it; the change applies on its next start. One that restarts Docker ends both,
with the sessions on them.

There is no other Wolf host, no failover and no failback. Loss of `xev` makes
both browsers unavailable until it returns.

A coordinator starts its browser containers through `xev`'s Docker API. The
Docker socket and host devices are never exposed through a network service, and
a coordinator's start removes only its own known runner containers.

Persistent browser homes and pairings lie on that host, no longer on replicated
storage. How they are backed up is part of the private operational record.

### Artifacts and backups

Keep Nix as the source of truth for browser inputs, build contexts, and runtime
behavior. Under GitOps ADR-052 and
[nix-config issue #372](https://git.alc.xyz/alcxyz/nix-config/issues/372),
which replace the original node-local image builds and mutable aliases, trusted
Forgejo CI publishes immutable registry artifacts and hosts and GitOps consume
them. Issue #372 records completed registry adoption through the producer and
consumer changes, including
[PR #377](https://git.alc.xyz/alcxyz/nix-config/pulls/377).

Host-native backup responsibilities remain independent of the cluster. Their
concrete storage and recovery design belongs in the private operational record.

## Acceptance Contract

Before completing retirement, verify that no control-plane membership,
persistent cluster replicas, or required system workloads depend on `xyz`.
Confirm protected browsers start and retain their expected input and persistence
behavior on the qualified worker, and confirm cluster system workloads remain
eligible on stable nodes. Retire passive rollback artifacts through ordinary storage housekeeping.

Artifact-ownership acceptance requires immutable images to be
published by trusted CI, consumed by the host and GitOps definitions, deployed,
and checked against the declared browser contract. Issue #372 records the
completed checks and the separate streaming-qualification limitation: that
recorded acceptance did not include end-to-end Moonlight streaming
qualification.

## Consequences

- Restarts and load on the workstation no longer affect the browsers.
- Loss or maintenance of `xev` interrupts both browser services until it
  returns or another host is deliberately qualified.
- Both coordinators share one physical GPU, so one browser session or another
  GPU workload can degrade the other.
- Artifact distribution follows the registry contract; its recorded acceptance
  does not imply new end-to-end streaming qualification.

## Alternatives considered

### Keep xyz and remove only background storage jobs

Rejected. This would retain most worker, GPU, networking, placement, and
qualification machinery for a fallback that is not operationally important.

### Keep xyz cordoned as a cold fallback

Rejected. A cold member still creates stale-node and runtime maintenance work.
A future fallback should be introduced as an explicitly supported worker.

### Retain automatic browser failover

Rejected for the current topology. Browser availability does not justify making
an interactive workstation part of the cluster failure and maintenance domain.
