# Archived ADRs

Superseded and retired ADRs, and the replaced text of amended ones. These
files are history, not current decisions; the current ADRs are in the
[ADR index](../README.md). Numbers stay reserved: a new ADR never reuses an
archived number.

| ADR | Title | Status |
|-----|-------|--------|
| [ADR-0001 history](0001-nixos-unstable-channel-history.md) | Use nixos-unstable as the primary nixpkgs channel | History of [ADR-0001](../0001-nixos-unstable-channel.md) |
| [ADR-0002 history](0002-nix-secrets-separate-repository-history.md) | Keep private infrastructure material outside nix-config | History of [ADR-0002](../0002-nix-secrets-separate-repository.md) |
| [ADR-0006 history](0006-four-tier-module-layering-history.md) | Four-tier module layering | History of [ADR-0006](../0006-four-tier-module-layering.md) |
| [ADR-0007 history](0007-filtered-nix-packages-overlay-history.md) | Custom packages in a separate repository with a filtered overlay | History of [ADR-0007](../0007-filtered-nix-packages-overlay.md) |
| [ADR-0008 history](0008-pkgsets-centralised-package-management-history.md) | Centralised package sets via pkgsets.nix | History of [ADR-0008](../0008-pkgsets-centralised-package-management.md) |
| [ADR-0011 history](0011-unified-keyboard-remapping-kanata-history.md) | Keyboard remapping with one shared kanata config on Linux and Karabiner on macOS | History of [ADR-0011](../0011-unified-keyboard-remapping-kanata.md) |
| [ADR-0012](0012-remote-dev-headless-wayland-over-vm.md) | Remote development via headless Wayland session instead of a VM | Retired 2026-11-02; local integration removed 2026-04-19 |
| [ADR-0013 history](0013-safe-nix-gc-no-generation-deletion-history.md) | Safe Nix GC with guarded generation retention | History of [ADR-0013](../0013-safe-nix-gc-no-generation-deletion.md) |
| [ADR-0016 history](0016-devlog-go-binary-with-weekly-hedgedoc-history.md) | Devlog as Go binary with weekly summaries | History of [ADR-0016](../0016-devlog-go-binary-with-weekly-hedgedoc.md) |
| [ADR-0017 history](0017-k3s-cluster-topology-history.md) | k3s cluster topology for the current homelab phase | History of [ADR-0017](../0017-k3s-cluster-topology.md) |
| [ADR-0021](0021-rustfs-s3-object-storage.md) | RustFS as S3-compatible object storage | Retired 2027-01-02 |
| [ADR-0022](0022-universal-agent-instructions.md) | Universal agent instructions via AGENTS.md | Moved to a private repository on 2026-10-29 |
| [ADR-0027](0027-wcap-pipewire-virtual-sink-audio-isolation.md) | Retired PipeWire virtual sink for per-app audio isolation (wcap) | Retired 2026-06-04 |
| [ADR-0028](0028-agent-instruction-sync-check.md) | Agent instruction sync via packaged check-agent-sync tool | Superseded by [ADR-0022](0022-universal-agent-instructions.md) |
| [ADR-0029 history](0029-shared-xdg-llm-config-history.md) | Shared XDG LLM config for local tooling | History of [ADR-0029](../0029-shared-xdg-llm-config.md) |
| [ADR-0030 history](0030-declarative-shared-user-policy-configs-history.md) | Declarative deployment for shared user policy configs | History of [ADR-0030](../0030-declarative-shared-user-policy-configs.md); live instruction links replaced 2026-11-02 |
| [ADR-0035 history](0035-host-kernel-policy-history.md) | Host kernel policy | History of [ADR-0035](../0035-host-kernel-policy.md) |
| [ADR-0038](0038-unifi-native-active-passive.md) | UniFi native NixOS active/passive runtime | Retired 2026-08-19, superseded by [ADR-0060](../0060-gateway-owned-unifi-and-independent-dns.md) |
| [ADR-0039](0039-xyz-zfs-s3-backup-target.md) | xyz ZFS-backed S3 target for cluster backups | Superseded by [ADR-0052](0052-xev-primary-k8s-backup-target.md) |
| [ADR-0040](0040-unifi-automatic-ha-target.md) | UniFi automatic HA target | Retired 2026-08-19, superseded by [ADR-0060](../0060-gateway-owned-unifi-and-independent-dns.md) |
| [ADR-0041 history](0041-native-forgejo-actions-runners-history.md) | Native Forgejo Actions runners | History of [ADR-0041](../0041-native-forgejo-actions-runners.md) |
| [ADR-0042](0042-shared-media-group-permissions.md) | Shared media group permissions for torrent and Stash storage | Superseded by the `tank` storage rebuild |
| [ADR-0043 history](0043-selective-external-nix-config-pattern-adoption-history.md) | Selective external nix-config pattern adoption | History of [ADR-0043](../0043-selective-external-nix-config-pattern-adoption.md) |
| [ADR-0044 history](0044-host-inventory-role-model-for-new-machines-history.md) | Host inventory role model for new machines | History of [ADR-0044](../0044-host-inventory-role-model-for-new-machines.md) |
| [ADR-0045 history](0045-xev-and-xps-kubernetes-node-onboarding-history.md) | xev and xps Kubernetes node onboarding | History of [ADR-0045](../0045-xev-and-xps-kubernetes-node-onboarding.md) |
| [ADR-0046 history](0046-remotely-managed-family-gaming-laptop-history.md) | Remotely managed family gaming laptop | History of [ADR-0046](../0046-remotely-managed-family-gaming-laptop.md) |
| [ADR-0047 history](0047-k8s-api-vip-history.md) | Kubernetes API floating VIP | History of [ADR-0047](../0047-k8s-api-vip.md) |
| [ADR-0050 history](0050-xyz-appstate-and-local-backup-boundary-history.md) | xyz appstate and local backup boundary | History of [ADR-0050](../0050-xyz-appstate-and-local-backup-boundary.md) |
| [ADR-0051 history](0051-xev-replaces-rpi0-k3s-server-history.md) | xev replaces rpi0 as a k3s server | History of [ADR-0051](../0051-xev-replaces-rpi0-k3s-server.md) |
| [ADR-0052](0052-xev-primary-k8s-backup-target.md) | xev primary Kubernetes backup target with xyz ZFS replica | Retired 2027-01-02 |
| [ADR-0052 history](0052-xev-primary-k8s-backup-target-history.md) | xev primary Kubernetes backup target with xyz ZFS replica | History of [ADR-0052](0052-xev-primary-k8s-backup-target.md) |
| [ADR-0053 history](0053-controller-first-xps-couch-session-history.md) | Controller-first XPS couch session | History of [ADR-0053](../0053-controller-first-xps-couch-session.md) |
| [ADR-0056 history](0056-containerized-remote-browser-streaming-history.md) | Containerized remote browser streaming | History of [ADR-0056](../0056-containerized-remote-browser-streaming.md) |
| [ADR-0057](0057-kubernetes-managed-protected-browser-mobility.md) | Kubernetes-managed Wolf browser mobility | Superseded by [ADR-0061](../0061-retire-xyz-k3s-agent.md) on 2026-08-28 |
| [ADR-0058 history](0058-xyz-dedicated-runtime-storage-history.md) | Dedicated xyz runtime storage | History of [ADR-0058](../0058-xyz-dedicated-runtime-storage.md) |
| [ADR-0059 history](0059-file-selective-home-backup-and-storage-monitoring-history.md) | File-selective home backup and host storage monitoring | History of [ADR-0059](../0059-file-selective-home-backup-and-storage-monitoring.md) |
| [ADR-0061 history](0061-retire-xyz-k3s-agent-history.md) | Retire the xyz k3s agent | History of [ADR-0061](../0061-retire-xyz-k3s-agent.md) |
| [ADR-0062 history](0062-xev-tank-storage-and-media-service-migration-history.md) | Move bulk storage ownership and media services to xev | History of [ADR-0062](../0062-xev-tank-storage-and-media-service-migration.md) |
| [ADR-0065 history](0065-narrow-xyz-game-session-compatibility-repairs-history.md) | Keep xyz game-session compatibility repairs narrow and event-scoped | History of [ADR-0065](../0065-narrow-xyz-game-session-compatibility-repairs.md) |
| [ADR-0067 history](0067-explicit-consumer-and-platform-validation-history.md) | Explicit consumer and platform validation | History of [ADR-0067](../0067-explicit-consumer-and-platform-validation.md) |
| [ADR-0068 history](0068-k8s-node-power-lifecycle-history.md) | Kubernetes node power lifecycle | History of [ADR-0068](../0068-k8s-node-power-lifecycle.md) |
| [ADR-0069 history](0069-maintained-project-dev-qa-history.md) | Maintained project development QA inputs | History of [ADR-0069](../0069-maintained-project-dev-qa.md) |
| [ADR-0070 history](0070-action-bound-credential-consent-history.md) | Action-bound credential consent | History of [ADR-0070](../0070-action-bound-credential-consent.md) |
| [ADR-0072 history](0072-isolated-runner-docker-history.md) | Isolate runner Docker execution in a bounded rootless service | History of [ADR-0072](../0072-isolated-runner-docker.md) |
| [ADR-0073 history](0073-native-macos-gui-apps-with-nix-managed-settings-history.md) | Native macOS GUI apps with Nix-managed settings | History of [ADR-0073](../0073-native-macos-gui-apps-with-nix-managed-settings.md) |
| [ADR-0074 history](0074-phased-podman-coexistence-history.md) | Qualify Podman through staged Docker coexistence | History of [ADR-0074](../0074-phased-podman-coexistence.md) |
| [ADR-0075](0075-agent-turn-efficiency-reporting.md) | Start with short model-usage summaries in T3 Code | Moved to a private repository on 2026-10-29 |
| [ADR-0076 history](0076-dms-lock-exact-head-publication-history.md) | Validate and merge DMS lock updates at an exact head | History of [ADR-0076](../0076-dms-lock-exact-head-publication.md) |
| [ADR-0077 history](0077-ai-stack-profile-outside-home-manager-history.md) | Update the AI stack in its own profile, outside Home Manager | History of [ADR-0077](../0077-ai-stack-profile-outside-home-manager.md) |
| [ADR-0078](0078-agent-pr-review-guard.md) | Guard agent PR merges with automated cross-model reviews | Moved to a private repository on 2026-10-29 |
| [ADR-0079](0079-agent-model-roles.md) | Name agent model roles instead of model versions | Moved to a private repository on 2026-10-29 |
| [ADR-0081](0081-forgejo-mcp-for-agents.md) | Give agents a Forgejo MCP client and guard its merges | Moved to a private repository on 2026-10-29 |
| [ADR-0083](0083-podman-cleanup-completion-fence.md) | Fence admission until Podman cleanup completion is known | Superseded by [ADR-0105](../0105-offline-podman-store-reset.md) on 2026-10-31 |
| [ADR-0083 history](0083-podman-cleanup-completion-fence-history.md) | Fence admission until Podman cleanup completion is known | History of [ADR-0083](0083-podman-cleanup-completion-fence.md) |
| [ADR-0084](0084-codex-mcp-credentials-in-file.md) | Keep Codex MCP OAuth credentials in a file, not the keyring | Moved to a private repository on 2026-10-29 |
| [ADR-0085](0085-one-role-vocabulary.md) | One role vocabulary for agents and tools | Moved to a private repository on 2026-10-29 |
| [ADR-0086 history](0086-released-tool-inputs-history.md) | Refresh released platform tools with tools-update | History of [ADR-0086](../0086-released-tool-inputs.md) |
| [ADR-0087 history](0087-side-by-side-dev-tools-history.md) | Install dev builds of released tools side by side | History of [ADR-0087](../0087-side-by-side-dev-tools.md) |
| [ADR-0089 history](0089-released-and-dev-app-inputs-history.md) | Released and dev app inputs | History of [ADR-0089](../0089-released-and-dev-app-inputs.md) |
| [ADR-0090 history](0090-install-bivrost-directly-history.md) | Install Bivrost directly, configured by the work flake | History of [ADR-0090](../0090-install-bivrost-directly.md) |
| [ADR-0091](0091-t3-thread-overview-skill.md) | Deploy a T3 thread overview skill that reads T3 state directly | Moved to a private repository on 2026-10-29 |
| [ADR-0092 history](0092-t3-preview-browser-from-nix-history.md) | Provide T3's preview browser from the Nix package | History of [ADR-0092](../0092-t3-preview-browser-from-nix.md) |
| [ADR-0093](0093-backlog-overview-skill.md) | Triage open issues and pull requests from one computed inventory | Moved to a private repository on 2026-10-29 |
| [ADR-0094 history](0094-browser-roles-history.md) | One Chromium browser (Brave Origin), Zen provisional | History of [ADR-0094](../0094-browser-roles.md) |
| [ADR-0096 history](0096-bounded-first-timer-freshness-history.md) | Bound the first-timer freshness exception after reboot | History of [ADR-0096](../0096-bounded-first-timer-freshness.md) |
| [ADR-0097 history](0097-ci-fast-runner-label-history.md) | Route opted-in CI jobs to fast hosts with a `ci-fast` label | History of [ADR-0097](../0097-ci-fast-runner-label.md) |
| [ADR-0099](0099-agent-github-app.md) | Agent sessions act on GitHub through a GitHub App | Moved to a private repository on 2026-10-29 |
| [ADR-0100 history](0100-instance-wide-podman-runners-history.md) | Register the Podman runners instance-wide | History of [ADR-0100](../0100-instance-wide-podman-runners.md) |
| [ADR-0101](0101-description-format-observation-trial.md) | Observe description formatting before deciding on enforcement | Moved to a private repository on 2026-10-29 |
| [ADR-0105 history](0105-offline-podman-store-reset-history.md) | Reset the Podman CI store offline while the runners are idle | History of [ADR-0105](../0105-offline-podman-store-reset.md) |
| [ADR-0102 history](0102-loopback-remote-view-of-xyz-history.md) | View and drive xyz's live desktop through a loopback wayvnc | History of [ADR-0102](../0102-loopback-remote-view-of-xyz.md): the PAM password and RSA-AES on a loopback TCP port, and the dated amendment lines, replaced 2026-11-01; the lock helper's retry of disabled outputs and its outputs fixed at the first blank, replaced 2026-11-12 |
| [ADR-0103](0103-ci-nix-cache-proxy.md) | Give CI jobs a read-only pull-through cache of the upstream Nix caches | Retired 2026-11-02, no measurable CI speedup |
| [ADR-0104 history](0104-ai-stack-on-system-nixpkgs-history.md) | Build nix-packages for the hosts with the hosts' own nixpkgs | History of [ADR-0104](../0104-ai-stack-on-system-nixpkgs.md) |
| [ADR-0106 history](0106-runner-hold-for-games-and-low-disk-history.md) | Hold the CI runners while a game runs or the disk is low | History of [ADR-0106](../0106-runner-hold-for-games-and-low-disk.md) |
| [ADR-0107 history](0107-update-entry-point-builds-before-commit-history.md) | One update entry point that builds the fleet before committing | History of [ADR-0107](../0107-update-entry-point-builds-before-commit.md) |
| [ADR-0108 history](0108-ram-scratch-for-podman-ci-jobs-history.md) | Keep Podman CI job scratch and volumes in RAM, images on disk | History of [ADR-0108](../0108-ram-scratch-for-podman-ci-jobs.md): one pool slot and a 16G scratch on xyz, replaced 2026-11-10, and CI's limits on xyz's slice beside the nix-daemon, replaced 2026-11-11, and volumes in the scratch, then volumes on disk, replaced 2026-11-12, and no zram swap on any host, replaced 2027-01-02 |
| [ADR-0109 history](0109-shared-read-only-nix-store-for-podman-ci-jobs-history.md) | Give Podman CI jobs a shared, read-only Nix store per host | History of [ADR-0109](../0109-shared-read-only-nix-store-for-podman-ci-jobs.md): offers from default-branch pushes only, and job offers through the drop directory, replaced 2026-11-09; paused offers, replaced 2026-11-10; the store only on xyz, and collection only by age and cap with the store on the CI disk, replaced 2026-11-10; 4G of filler staging on xyz, replaced 2026-11-10 |
