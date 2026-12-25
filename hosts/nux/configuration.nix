# nix-config/hosts/nux/configuration.nix
{
  pkgs,
  inputs,
  username,
  hostName,
  configDir,
  lib,
  ...
}: let
  # k3s Traefik on standard ports (Docker Traefik decommissioned)
  traefikConfig = pkgs.writeText "traefik-config.yaml" ''
    apiVersion: helm.cattle.io/v1
    kind: HelmChartConfig
    metadata:
      name: traefik
      namespace: kube-system
    spec:
      valuesContent: |
        deployment:
          replicas: 2
        podDisruptionBudget:
          enabled: true
          minAvailable: 1
        ports:
          web:
            exposedPort: 80
            forwardedHeaders:
              trustedIPs:
                - 10.42.0.0/16
          websecure:
            exposedPort: 443
            forwardedHeaders:
              trustedIPs:
                - 10.42.0.0/16
        service:
          spec:
            externalTrafficPolicy: Local
        ingressRoute:
          dashboard:
            enabled: false
        api:
          dashboard: true
          insecure: false
  '';
in {
  imports = [
    ./hardware-configuration.nix
    "${configDir}/modules/nixos/common/default.nix"
    "${configDir}/modules/nixos/common/server.nix"
    "${configDir}/modules/nixos/services/forge-mirror-audit/default.nix"
    "${configDir}/modules/nixos/services/forgejo-actions-runner/default.nix"
    "${configDir}/modules/nixos/services/k8s-api-vip/default.nix"
    inputs.nix-secrets.nixosModules.k8sApiVipPolicy
    inputs.nix-secrets.nixosModules.k3sClusterSecrets
    inputs.nix-secrets.nixosModules.openbaoClusterPolicy
    "${configDir}/modules/nixos/services/rustfs-native/default.nix"
    inputs.nix-secrets.nixosModules.rustfsApplicationPolicy
    "${configDir}/modules/nixos/virtualisation/k3s/default.nix"
    "${configDir}/modules/nixos/virtualisation/longhorn-prereqs/default.nix"
    "${configDir}/modules/nixos/services/netbird/default.nix"
  ];

  alc.private.openbaoClusterPolicy.enable = true;
  alc.private.rustfsApplication.enable = true;
  alc.private.rustfsApplication.vipEnable = true;

  boot.kernelPackages = pkgs.linuxPackages_latest;

  alc.distributedBuildClient.enable = true;

  services.forge-mirror-audit = {
    enable = true;
    schedule = "*-*-* 00/8:00:00"; # every 8 hours
    # Findings go to the audit's own check, pinged through the storage
    # monitor's project base, instead of failing the boot check.
    alert.enable = true;
  };

  k3s = {
    enable = true;
    nodeIp = "192.168.1.15";
    nodeInterface = "eno1";
    # nex is the retained authoritative member during nux root replacement.
    # A clean nux must join it, never initialize an independent etcd cluster.
    serverAddr = "https://192.168.1.16:6443";
    tlsSans = [
      "k8s-api.local"
      "192.168.1.250"
    ];
  };

  # The target 1 TB NVMe deliberately shares its root filesystem with
  # Longhorn. The bind mount distinguishes intentional root-backed storage
  # from an accidental ordinary directory at /var/lib/longhorn and lets the
  # fail-closed storage guard remain authoritative.
  system.activationScripts.longhornDataDirectory.text = ''
    install -d -m 0755 /var/lib/longhorn-data
  '';

  fileSystems."/var/lib/longhorn" = {
    device = "/var/lib/longhorn-data";
    fsType = "none";
    options = [
      "bind"
      "nofail"
    ];
  };

  alc.longhornPrereqs.storageMountUnit = "var-lib-longhorn.mount";

  networking.hosts."192.168.1.250" = ["k8s-api.local"];

  services.netbird.managed.enable = true;

  # Off, so that no CI job runs beside the host's own services or fills their
  # disk (ADR-0041). The settings stay for when they are turned on again.
  services.forgejo-actions-runner = {
    enable = false;
    package = pkgs.callPackage "${inputs.nix-packages}/pkgs/forgejo-runner-cancellation" {};
    # Hold the runners while the disk is low, and report a runner left off
    # (ADR-0106).
    runnerHold = {
      diskSpace.enable = true;
      alert.enable = true;
    };
    # Reset the Podman store offline while the runners are idle (ADR-0105).
    # Leftovers reset the 4G scratch at 25% (1G) or the volume filesystem at
    # 25% (about 0.9G; its inode tables take 6.25% of the 4G device), so a
    # pool job still has 3G of scratch and about 2.8G of volumes (ADR-0108).
    podmanStoreReset = {
      enable = true;
      scratchTriggerPercent = 25;
    };
    # Engines pull docker.io images through the LAN cache, falling back to
    # docker.io when it is down (#917).
    registryMirror = "registry-cache.alc.xyz";
    registryMirrorCaFile = ../../modules/nixos/services/forgejo-actions-runner/registry-cache-ca.crt;
    isolatedDocker.enable = true;
    isolatedDocker.retention.enable = true;
    podmanCanary = {
      enable = true;
      package = pkgs.callPackage "${inputs.nix-packages}/pkgs/forgejo-runner-cancellation" {};
      labels = [
        "forgejo-podman:docker://docker.io/library/docker:27-cli"
      ];
      # nux resolves through NetBird DNS, whose oversized UDP answers
      # aardvark-dns cannot decode; jobs use the LAN resolvers instead.
      dnsServers = ["192.168.1.3" "192.168.1.4"];
      # Job throwaway data in RAM, images on disk (ADR-0108, #1027). The
      # tmpfs counts against the CI memory limits below.
      # The 8G a pool job had in the tmpfs is split in two: 4G of tmpfs for
      # its container layers, and 4G of zram for its volumes, where BuildKit
      # builds that run dpkg work (ADR-0108).
      scratch = {
        enable = true;
        size = "4G";
        volumes = {
          enable = true;
          size = "4G";
        };
      };
      # A shared, read-only Nix store for Podman Nix jobs (ADR-0109, #1038).
      nixCache = {
        enable = true;
        # On /var/lib, the NVMe disk that also holds its CI store.
        dataPath = "/var/lib/forgejo-ci-nix-cache";
        # Small staging for flake inputs: the filler runs in the CI slice,
        # whose budget here holds the 4G scratch and the job; it adds paths
        # only between jobs, but a job can start while it stages an input.
        stageSize = "1G";
        # The system disk also holds the Podman store, whose reset fires at
        # 70% used: the filler stops adding, and evicts, at 65% used.
        minFreePercent = 35;
        offers = {
          forge = "https://git.alc.xyz";
          repos = ["alcxyz/nix-packages"];
        };
      };
    };
    resourcePolicy.enable = true;
    # k3s leaves headroom on this host; raised from the 50% default (#957).
    resourcePolicy.cpuQuotaPercent = 75;
    # The cluster comes first: CI stays at half the memory, with the throttle
    # a few points below, and its 4G of zram for volumes, which no cgroup is
    # charged for, comes off both limits (about 12.8%). The throttle holds
    # the 4G scratch beside the pool job and the rarely used Docker slot's
    # job, about 6G for both (ADR-0108).
    resourcePolicy.memoryHigh = "32%";
    resourcePolicy.memoryMax = "37%";
    # 8 threads shared with k3s and storage: one job per runner (ADR-0041).
    capacity = 1;
    labels = [
      "forgejo-docker:docker://node:20-bookworm"
    ];
  };

  # NFS mount from xyz — shared state for gitops tools (tokens, cross-host config)
  fileSystems."/mnt/gitops-state" = {
    device = "192.168.1.10:/home/alc/.local/share/gitops-state";
    fsType = "nfs";
    options = [
      "nfsvers=4"
      "soft"
      "timeo=15"
      "x-systemd.automount"
      "x-systemd.idle-timeout=600"
    ];
  };

  systemd.tmpfiles.rules = [
    # k3s Traefik manifest
    "d /var/lib/rancher/k3s/server/manifests 0755 root root -"
    "L+ /var/lib/rancher/k3s/server/manifests/traefik-config.yaml - - - - ${traefikConfig}"
  ];

  nix.settings.max-jobs = 1; # prefer xyz for builds, but allow local fallback

  networking.hosts."127.0.0.1" = ["git.local"];
}
