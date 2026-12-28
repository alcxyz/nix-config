# ADR-0068: Kubernetes node power lifecycle

**Status:** Accepted
**Date:** 2026-07-12, amended 2026-11-03 (nixfleet's Go command replaces the Bash helpers, nix-packages#552)
**History:** [replaced text](archive/0068-k8s-node-power-lifecycle-history.md)
**On hold:** since 2026-12-26 k3s is stopped on all three servers and its data kept ([ADR-0111](0111-stop-k3s-on-a-host-that-keeps-its-data.md)). This decision applies again when it is started. `kreboot`, `koff` and `kon` are no longer installed (2026-12-28), and `nixfleet off` and `nixfleet on` last ship in nixfleet 0.38.0 (nix-packages), so starting k3s again needs them back or a new decision
**Applies to:** k3s nodes; `kreboot`, `koff` and `kon` (nix-packages `k8s-node-reboot`), which run nixfleet's `k8s-node-power reboot|off|on`; `nixfleet off|on`; and `nixfleet reboot` for nodes (nix-packages ADR-0010)

This decision was originally published as ADR-0036. It was renumbered to
ADR-0068 to distinguish it from the host-inventory decision; the original
[document path](0036-k8s-node-power-lifecycle.md) remains a compatibility pointer.

## Context

A Kubernetes node can report a successful drain while CSI detach and host-side
filesystem cleanup are still in progress. A power action can also be accepted
without actually starting a new boot. Treating either state as success risks
filesystem journal errors and returning an unchanged node to scheduling.

## Decision

Routine k3s node power operations use the shared Kubernetes-aware helpers:
`kreboot`, `koff` and `kon`, which run nixfleet's Go node power command
(nix-packages#552 retired the Bash tool it was ported from), or `nixfleet
reboot` for several hosts. Before a power action, the helper must:

1. pass cluster health checks;
2. cordon and drain application workloads unless explicitly told to skip the
   drain, while leaving the node-local Longhorn instance-manager in place;
3. wait for controller-owned workloads to settle;
4. verify that no Longhorn volume is attached to the node; and
5. verify that the node has no Longhorn `VolumeAttachment` or CSI global mount;
   and
6. reconcile only detached Longhorn iSCSI sessions whose block devices are
   unmounted, have no holders, and are not open, then verify that no session
   remains.

Open-iSCSI node records are persistent host cache, not volume data. When a
validated detached session has an older record containing a setting removed by
Open-iSCSI 2.1.12, the helper removes only that obsolete field before using
`iscsiadm` to log out the exact target and delete its record. Any attachment,
mount, holder, open device, unexpected target name, or ambiguous host state
remains a hard stop. `--check-only` validates that reconciliation would be safe
without changing a session or record. Host activation also removes that exact
obsolete field from retained records so a package upgrade cannot leave the
Open-iSCSI cache unreadable before the next maintenance operation.

Before cordoning, the helper plans CloudNativePG primary switchovers to healthy
replicas on surviving Ready, schedulable stable nodes. A power operation uses
the operator's supported promotion interface and waits for full cluster health
before continuing; `--check-only` validates and reports the same plan without
changing it. Other zero-disruption PDBs that cover a Pod on the node, in that
Pod's own namespace, remain immediate preflight failures instead of consuming
the full drain timeout. Pod capacity is evaluated in aggregate across the
remaining Ready, schedulable stable nodes after accounting for the target's
evictable pods, which leave out the instance-manager that stays on the node;
an individually busy node does not block maintenance when another stable node
has the required headroom.

The Longhorn health gate requires every attached or attaching volume to have a
live desired replica count of at least three before it waits for `healthy`
robustness. This is checked separately and fails immediately: changing a
StorageClass default does not update an existing Volume object, and waiting
cannot repair that policy drift while rebuild admission is deliberately
closed. Detached retained volumes do not block a node power operation because
they are outside the active attachment path; the GitOps replica-policy audit
owns their migration or retirement decision.

The Longhorn instance-manager is excluded from eviction with a Pod selector.
Its PDB remains authoritative, but does not prevent application workloads from
being drained or require healthy replica processes to be deleted before a
short host reboot. The storage-detach and host-session gates remain mandatory.

After a drain, the helper verifies that active Longhorn volumes are attached
away from the target and retain healthy replicas on at least two surviving
nodes. CloudNativePG clusters must retain a Ready primary away from the target
and enough Ready instances for one-node-down operation. Full Longhorn and
CloudNativePG health is required again after the node is returned to service.

A controller whose Pod template can match only the maintenance target cannot
recover while that node is cordoned. This includes explicit hostname pinning
and custom node-label selectors or required node affinity for which no Ready,
schedulable survivor matches. The pre-reboot displaced workload gate records
but defers such a controller instead of waiting on an impossible condition.
After reboot and uncordon, the ordinary rollout gate requires every recorded
controller to settle. Resumed reboot and split power-off/power-on flows
reconstruct the deferred set from Pending Pods so they retain the same
post-return verification.

Longhorn marks replicas on a briefly unavailable node as failed, then retains
them for `replica-replenishment-wait-interval` so they can be reused through a
delta or fast rebuild instead of replaced by a full copy. The default recovery
timeout must exceed that interval plus bounded rebuild time. If the cluster
sets `concurrent-replica-rebuild-per-node-limit` to `0`, automatic admission is
disabled. When the helper encounters degraded attached volumes in this state,
it temporarily admits two rebuilds per node, waits for the retained replicas to
return through the bounded queue, and restores the original value on success or
process exit. This remains below Longhorn's ordinary default of five while
avoiding an unnecessarily serialized recovery for a node carrying many
volumes. A full storage-node restart can therefore need the reuse interval plus
the complete queue; the default health wait allows 90 minutes and reports the
temporary admission state. Recovery output is
aggregated by the number of unhealthy attached volumes and rate-limited to one
progress report every five minutes; the complete list is printed only if the
deadline expires. This keeps the helper waiting on the real safety gate without
flooding the operator while preserving the cluster's normally closed rebuild
policy.

An already cordoned node is not treated as a fresh maintenance target. Another
power cycle requires `--resume-maintenance`, which verifies the existing
cordon, permits only maintenance Pods, repeats storage-detach and survivor
checks, and fails closed on ambiguity. `--check-only` runs the corresponding
fresh or resumed preflight without changing Kubernetes or host state. For a
power-on, `kon --check-only` checks once, without waiting, that the node is
cordoned, back on SSH and Ready, and that the network, storage, database and
self-fence health gates before its uncordon pass; whether the agent's
heartbeat is fresh needs the baseline write, so only the power-on checks it.

For reboot, the helper records the host boot ID before the action. SSH must
become unavailable, return within the configured timeout, and expose a different
boot ID before the node can be uncordoned.

After the node reports Ready, its Kubernetes InternalIP must match the Flannel
public-IP annotation before scheduling resumes. A failure after the cordon but
before storage detachment, such as a failed drain or a displaced workload that
does not recover, uncordons the node again: nothing on it has changed beyond
the Pods the drain moved (nix-packages#576). From storage detachment on,
remote reboot-command failures included, the node stays cordoned for diagnosis
instead of automatically returning an uncertain node to service, as do a node
a resumed maintenance found cordoned, an interrupted run and a run given
`--leave-cordoned`.

K3s nodes configure a bounded systemd reboot watchdog by default. The timeout
is host-qualified and may be disabled when that host's firmware reset path is
unvalidated or known to wedge. Runtime watchdog policy remains separate because
it also depends on host hardware validation.

Do not run a distribution-provided cluster kill-all script as a routine reboot
step on a node with attached CSI storage. It is a recovery tool, not a storage
drain mechanism.

For a k3s server with a self-fence agent, ADR-0082 adds fence-state gates:
before cordoning and again before the power action, after stopping the agent,
and before uncordon.

## Consequences

A maintenance operation stops safely and leaves the node cordoned when storage
detach, SSH transition, boot identity, readiness, the returned node's network,
the self-fence gates from storage detachment on (ADR-0082), or storage and database survivability after
the power action cannot be verified. An operator must diagnose
the failed gate and resume explicitly; the helper does not reinterpret an
ambiguous power state as success. A drain or displaced-workload failure before
storage detachment instead returns the node to service uncordoned, and the
operator retries the whole operation rather than resuming it. Of the storage
and database checks, the uncordon waits only for survivability, besides the
boot, readiness, network and self-fence gates above; the full health checks
that follow it (displaced workloads Ready, Longhorn rebuilt, CloudNativePG
streaming) fail the operation without re-cordoning the node, which by then
already serves workloads, so the operator diagnoses those from a schedulable
node.
