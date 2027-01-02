# hosts/xyz/storage.nix
{
  config,
  pkgs,
  lib,
  ...
}: let
  cfg = config.xyz.storage.policy;
  zfsPackage = config.boot.zfs.package;
  runtimePool = cfg.runtime.pool;
  runtimeDatasets = cfg.runtime.datasets;
  isolatedDockerEnabled = config.services.forgejo-actions-runner.isolatedDocker.enable;
  forgejoDockerConfigured =
    runtimeDatasets.forgejo-docker != null && cfg.runtime.forgejoDockerQuota != null;
  forgejoDockerStorageEnabled = isolatedDockerEnabled && forgejoDockerConfigured;
  forgejoDockerDataset =
    if forgejoDockerStorageEnabled
    then runtimeDatasets.forgejo-docker
    else "";
  forgejoDockerQuota =
    if forgejoDockerStorageEnabled
    then cfg.runtime.forgejoDockerQuota
    else "";
  forgejoDockerMountUnit = "var-lib-forgejo\\x2ddocker.mount";
  retiredK3sRuntimeDataset = cfg.runtime.retiredK3sDataset;
  appStateDatasets = cfg.appState.datasets;
  appStateBackupPool = cfg.localBackup.pool;
  appStateBackupRoot = cfg.localBackup.appStateRoot;
  appStateReplicationCommands = lib.concatMapStringsSep "\n" (name: ''
    replicate_dataset \
      ${lib.escapeShellArg appStateDatasets.${name}} \
      ${lib.escapeShellArg "${appStateBackupRoot}/${name}"} \
      include-parent \
      ${lib.boolToString (appStateRetention != null)}
  '') (builtins.attrNames appStateDatasets);
  appStateVerifyCommands = lib.optionalString (appStateRetention != null) (lib.concatMapStringsSep "\n" (name: ''
    verify_history \
      ${lib.escapeShellArg appStateDatasets.${name}} \
      ${lib.escapeShellArg "${appStateBackupRoot}/${name}"}
  '') (builtins.attrNames appStateDatasets));
  appStatePruneCommands = lib.optionalString (appStateRetention != null) ''
    prune_verified ${toString appStateRetention.daily} ${toString appStateRetention.weekly} ${toString appStateRetention.monthly}
  '';
  appStateRetention = cfg.localBackup.appStateRetention;
  replicateK8s = cfg.localBackup.replicateK8s;
  k8sBackupDataset =
    if cfg.localBackup.k8sDataset == null
    then ""
    else cfg.localBackup.k8sDataset;
  k8sBackupRoot =
    if cfg.localBackup.k8sRoot == null
    then ""
    else cfg.localBackup.k8sRoot;
  gamesPool = cfg.games.pool;
  gamesDataset = cfg.games.dataset;
  gamesMountpoint = cfg.games.mountpoint;
  runtimeStoragePolicy = pkgs.writeShellScriptBin "xyz-runtime-storage-policy" (
    lib.replaceStrings
    [
      "@path@"
      "@runtime_pool@"
      "@docker_dataset@"
      "@steam_headless_dataset@"
      "@forgejo_docker_dataset@"
      "@forgejo_docker_quota@"
      "@retired_k3s_dataset@"
    ]
    [
      (lib.makeBinPath [pkgs.coreutils pkgs.util-linux zfsPackage])
      (lib.escapeShellArg runtimePool)
      (lib.escapeShellArg runtimeDatasets.docker)
      (lib.escapeShellArg runtimeDatasets.steam-headless)
      (lib.escapeShellArg forgejoDockerDataset)
      (lib.escapeShellArg forgejoDockerQuota)
      (lib.escapeShellArg retiredK3sRuntimeDataset)
    ]
    (builtins.unsafeDiscardStringContext (builtins.readFile ./xyz-runtime-storage-policy.sh))
  );
  localBackup = pkgs.writeShellScriptBin "xyz-local-backup" (
    lib.replaceStrings
    [
      "@path@"
      "@backup_pool@"
      "@lock_label@"
      "@app_state_replication_commands@"
      "@app_state_verify_commands@"
      "@app_state_prune_commands@"
      "@replicate_k8s@"
      "@k8s_backup_dataset@"
      "@k8s_backup_root@"
    ]
    [
      (lib.makeBinPath [pkgs.coreutils pkgs.util-linux pkgs.sanoid zfsPackage])
      (lib.escapeShellArg appStateBackupPool)
      cfg.localBackup.lockLabel
      appStateReplicationCommands
      appStateVerifyCommands
      appStatePruneCommands
      (lib.boolToString replicateK8s)
      (lib.escapeShellArg k8sBackupDataset)
      (lib.escapeShellArg k8sBackupRoot)
    ]
    (builtins.unsafeDiscardStringContext (builtins.readFile ./xyz-local-backup.sh))
  );
  mkLocalBackupService = backupName: description: {
    inherit description;
    after = ["zfs-mount.service"];
    requires = ["zfs-mount.service"];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${localBackup}/bin/xyz-local-backup ${backupName}";
      TimeoutStartSec = "12h";
      Slice = "xyz-backups.slice";
      Nice = 15;
      IOSchedulingClass = "idle";
      CPUSchedulingPolicy = "idle";
    };
  };
  mkLocalBackupTimer = onCalendar: description: {
    inherit description;
    wantedBy = ["timers.target"];
    timerConfig = {
      OnCalendar = onCalendar;
      Persistent = false;
      RandomizedDelaySec = "0";
    };
  };
  gamesDatasetPrepare = pkgs.writeShellScriptBin "xyz-games-dataset-prepare" (
    lib.replaceStrings
    [
      "@path@"
      "@games_dataset@"
      "@games_mountpoint@"
      "@games_pool@"
    ]
    [
      (lib.makeBinPath [pkgs.coreutils pkgs.util-linux zfsPackage])
      (lib.escapeShellArg gamesDataset)
      (lib.escapeShellArg gamesMountpoint)
      (lib.escapeShellArg gamesPool)
    ]
    (builtins.unsafeDiscardStringContext (builtins.readFile ./xyz-games-dataset-prepare.sh))
  );
in {
  imports = [
    ./storage-policy-options.nix
    ../../modules/nixos/hardware/zfs-latest-kernel.nix
  ];

  config = {
    assertions = [
      {
        assertion =
          !replicateK8s
          || (
            k8sBackupDataset
            != ""
            && k8sBackupRoot != ""
            && k8sBackupDataset != k8sBackupRoot
            && cfg.localBackup.k8sSchedule != null
            && cfg.localBackup.k8sSchedule != ""
          );
        message = "Local Kubernetes backup replication requires distinct source and destination datasets and a schedule.";
      }
      {
        assertion =
          !isolatedDockerEnabled
          || forgejoDockerConfigured;
        message = "Isolated runner Docker on xyz requires a dedicated runtime dataset and quota.";
      }
    ];

    # ==================== ZFS ====================
    environment.systemPackages = [
      localBackup
      gamesDatasetPrepare
      runtimeStoragePolicy
      zfsPackage
      pkgs.acl
      pkgs.gptfdisk
      pkgs.mergerfs
      pkgs.mergerfs-tools
      pkgs.parted
      pkgs.rsync
      pkgs.smartmontools
      pkgs.xfsprogs
    ];
    boot.zfs.extraPools = [runtimePool];
    # Keep swap as an OOM safety net, but prefer retaining latency-sensitive
    # desktop and game memory over filesystem cache during routine pressure.
    boot.kernel.sysctl."vm.swappiness" = 10;
    # Swap to compressed RAM first. Swapping wrote 65 GB in 12.5 hours to the
    # system drive, a fifth of all its writes (#1283). The disk swap has a
    # lower priority and takes what does not fit.
    zramSwap = {
      enable = true;
      memoryPercent = 25;
    };
    # Start a commit to the pools every 15 s instead of every 5 s. Databases
    # and logs rewrite the same blocks all the time, and each commit writes
    # them again (#1283). A power cut loses what a program did not force to
    # disk since the last finished commit: about 15 s, and longer while a busy
    # drive is still writing one.
    boot.kernel.sysfs.module.zfs.parameters.zfs_txg_timeout = 15;

    fileSystems."/var/lib/calibre" = {
      device = appStateDatasets.calibre;
      fsType = "zfs";
      options = ["nofail"];
    };
    fileSystems."/var/lib/calibre-web" = {
      device = appStateDatasets.calibre-web;
      fsType = "zfs";
      options = ["nofail"];
    };
    fileSystems."/var/lib/plex" = {
      device = appStateDatasets.plex;
      fsType = "zfs";
      options = ["nofail"];
    };
    fileSystems."/var/lib/qbittorrent" = {
      device = appStateDatasets.qbittorrent;
      fsType = "zfs";
      options = ["nofail"];
    };
    fileSystems."/var/lib/stash" = {
      device = appStateDatasets.stash;
      fsType = "zfs";
      options = ["nofail"];
    };
    fileSystems."/var/lib/docker" = {
      device = runtimeDatasets.docker;
      fsType = "zfs";
      options = ["nofail"];
    };
    fileSystems."/var/lib/forgejo-docker" = lib.mkIf forgejoDockerStorageEnabled {
      device = forgejoDockerDataset;
      fsType = "zfs";
      options = ["nofail"];
    };
    fileSystems."/var/lib/steam-headless" = {
      device = runtimeDatasets.steam-headless;
      fsType = "zfs";
      options = ["nofail"];
    };

    systemd.services.xyz-runtime-storage-policy = {
      description = "Enforce and verify xyz runtime storage policy";
      after =
        [
          "zfs-mount.service"
          "var-lib-docker.mount"
          "var-lib-steam\\x2dheadless.mount"
        ]
        ++ lib.optional forgejoDockerStorageEnabled forgejoDockerMountUnit;
      requires =
        [
          "zfs-mount.service"
          "var-lib-docker.mount"
          "var-lib-steam\\x2dheadless.mount"
        ]
        ++ lib.optional forgejoDockerStorageEnabled forgejoDockerMountUnit;
      before =
        [
          "docker.service"
          "xyz-appstate-backup.service"
        ]
        ++ lib.optional forgejoDockerStorageEnabled "forgejo-runner-docker.service";
      wantedBy = ["multi-user.target"];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${runtimeStoragePolicy}/bin/xyz-runtime-storage-policy";
      };
    };

    systemd.services.xyz-appstate-backup =
      lib.recursiveUpdate
      (mkLocalBackupService "appstate" "Replicate xyz appstate datasets to the local backup pool")
      {
        after = ["xyz-runtime-storage-policy.service"];
        requires = ["xyz-runtime-storage-policy.service"];
      };
    systemd.services.xyz-k8s-backup = lib.mkIf replicateK8s (
      lib.recursiveUpdate
      (mkLocalBackupService "k8s" "Replicate xyz k8s backup dataset to the local backup pool")
      {
        # If the mirror is still activating, snapshot only after its verified
        # checkpoint has finished instead of capturing mid-copy state.
        after = [
          "zfs-mount.service"
          "k8s-backup-s3-mirror.service"
        ];
      }
    );

    systemd.services.xyz-games-dataset = {
      description = "Prepare xyz games dataset";
      after = ["zfs-mount.service"];
      requires = ["zfs-mount.service"];
      wantedBy = ["multi-user.target"];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${gamesDatasetPrepare}/bin/xyz-games-dataset-prepare";
      };
    };

    systemd.timers.xyz-appstate-backup = mkLocalBackupTimer cfg.localBackup.appStateSchedule "Daily xyz appstate backup";
    systemd.timers.xyz-k8s-backup = lib.mkIf replicateK8s (mkLocalBackupTimer cfg.localBackup.k8sSchedule "Daily xyz k8s backup replication");

    systemd.slices.xyz-backups = {
      description = "Contention-aware xyz backup workloads";
      sliceConfig = {
        CPUWeight = 10;
        IOWeight = 10;
      };
    };

    systemd.services.xyz-home-backup.serviceConfig.Slice = "xyz-backups.slice";
    systemd.services.snapshot-restic-home-maintenance.serviceConfig.Slice = "xyz-backups.slice";
    systemd.services.snapshot-restic-home-full-check.serviceConfig.Slice = "xyz-backups.slice";

    # Docker - ZFS relationship

    systemd.services.docker = {
      after = [
        "zfs-mount.service"
        "zfs-import.target"
        "zfs-auto-unlock.service"
        "xyz-runtime-storage-policy.service"
      ];

      requires = [
        "zfs-mount.service"
        "zfs-auto-unlock.service"
        "xyz-runtime-storage-policy.service"
      ];
    };

    # Without the runners there is no engine to attach this to. Its storage and
    # the policy unit stay as they are: a change there would restart docker.service.
    systemd.services.forgejo-runner-docker = lib.mkIf (forgejoDockerStorageEnabled && config.services.forgejo-actions-runner.enable) {
      after = [
        "zfs-mount.service"
        "zfs-import.target"
        "zfs-auto-unlock.service"
        "xyz-runtime-storage-policy.service"
      ];
      requires = [
        "zfs-mount.service"
        "zfs-auto-unlock.service"
        "xyz-runtime-storage-policy.service"
      ];
    };
    services.forgejo-actions-runner.cachePressure.mountPoint =
      lib.mkIf forgejoDockerStorageEnabled "/var/lib/forgejo-docker";

    systemd.services.calibre-web = {
      requires = [
        "var-lib-calibre.mount"
        "var-lib-calibre\\x2dweb.mount"
      ];
      after = [
        "var-lib-calibre.mount"
        "var-lib-calibre\\x2dweb.mount"
      ];
    };
    systemd.services.plex = {
      requires = ["var-lib-plex.mount"];
      after = ["var-lib-plex.mount"];
    };
    systemd.services.qbittorrent = {
      requires = ["var-lib-qbittorrent.mount"];
      after = ["var-lib-qbittorrent.mount"];
    };
    systemd.services.stash = {
      requires = ["var-lib-stash.mount"];
      after = ["var-lib-stash.mount"];
    };
  };
}
