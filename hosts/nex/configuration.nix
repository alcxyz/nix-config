# nix-config/hosts/nex/configuration.nix
{
  pkgs,
  inputs,
  configDir,
  username,
  ...
}: {
  imports = [
    ./hardware-configuration.nix
    "${configDir}/modules/nixos/common/default.nix"
    "${configDir}/modules/nixos/common/server.nix"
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
    "${configDir}/modules/nixos/services/pressure-recorder/default.nix"
  ];

  alc.private.openbaoClusterPolicy.enable = true;
  alc.private.rustfsApplication.enable = true;
  alc.private.rustfsApplication.vipEnable = true;

  boot.kernelPackages = pkgs.linuxPackages_latest;

  # The incoming XG6 has a single large ext4 root filesystem. Use it
  # deliberately for Longhorn while preserving the mountpoint guard: the bind
  # mount distinguishes intentional root-backed storage from an accidental
  # ordinary directory at /var/lib/longhorn.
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

  alc.distributedBuildClient.enable = true;

  # The cluster is stopped and its data kept (ADR-0111).
  k3s = {
    enable = false;
    stopped.enable = true;
    nodeIp = "192.168.1.16";
    nodeInterface = "eno1";
    serverAddr = "https://k8s-api.local:6443";
    tlsSans = [
      "k8s-api.local"
      "192.168.1.250"
    ];
  };

  services.netbird.managed.enable = true;

  # Receives the pressure record and the kernel console of xev.
  services.pressure-recorder.receiver = {
    enable = true;
    listenAddress = "192.168.1.16";
    allowedSources = ["192.168.1.13"];
    netconsole.sources.xev.address = "192.168.1.13";
    # Read-only, so the record can be read at a freeze without root.
    readers = [username];
  };

  services.forgejo-actions-runner = {
    enable = true;
    package = pkgs.callPackage "${inputs.nix-packages}/pkgs/forgejo-runner-cancellation" {};
    # Hold the runners while the disk is low, and report a runner left off
    # (ADR-0106).
    runnerHold = {
      diskSpace = {
        enable = true;
        # Lower than the other hosts' 15% and 20% while the data of the stopped
        # cluster still fills the disk. Even 10% is 90 GiB here. Remove both
        # lines when that data is gone.
        drainFreePercent = 10;
        recoveryFreePercent = 14;
      };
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
    isolatedDocker.enable = true;
    isolatedDocker.retention.enable = true;
    podmanCanary = {
      enable = true;
      package = pkgs.callPackage "${inputs.nix-packages}/pkgs/forgejo-runner-cancellation" {};
      labels = [
        "forgejo-podman:docker://docker.io/library/docker:27-cli"
      ];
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

  nix.settings.max-jobs = 1; # prefer xyz for builds, but allow local fallback

  networking.hosts = {
    "192.168.1.16" = ["nex"];
    "192.168.1.250" = ["k8s-api.local"];
  };
}
