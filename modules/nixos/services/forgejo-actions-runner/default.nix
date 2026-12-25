{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  cfg = config.services.forgejo-actions-runner;
  resourcePolicyCfg = cfg.resourcePolicy;
  isolated = cfg.isolatedDocker.enable;
  dockerService =
    if isolated
    then "forgejo-runner-docker.service"
    else "docker.service";
  dockerSocket = lib.removePrefix "unix://" cfg.dockerHost;

  settingsFormat = pkgs.formats.yaml {};
  inherit (cfg) stateDir;
  runtimeDir = "/run/forgejo-runner";
  envFile = "${runtimeDir}/${cfg.name}.env";
  nameFile = "${stateDir}/.runner-name";
  # Marks every job container as this runner's, for the orphan monitor.
  runnerContainerLabel = "io.alc.forgejo-runner=${cfg.name}";

  secretName = key: "forgejo_runner_${key}";
  secretPath = key: "/run/secrets/${secretName key}";

  jobTimeout = "${toString cfg.jobTimeoutSeconds}s";
  shutdownTimeout = "${toString cfg.shutdownTimeoutSeconds}s";
  # After the shutdown timeout the runner cancels its jobs and removes their
  # containers, each removal bounded to a minute.
  serviceStopTimeout = "${toString (cfg.shutdownTimeoutSeconds + 300)}s";

  secretKeys = lib.unique (["runner_token"] ++ lib.attrValues cfg.secretEnv);

  allEnvNames = lib.unique ((lib.attrNames cfg.jobEnv) ++ (lib.attrNames cfg.secretEnv));
  containerRuntimeOptions = lib.concatStringsSep " " (
    (map (name: "-e ${name}") allEnvNames)
    ++ cfg.containerOptions
    ++ ["--label=${runnerContainerLabel}"]
  );

  runnerConfig = settingsFormat.generate "forgejo-runner-config.yaml" {
    log.level = cfg.logLevel;
    runner = {
      file = ".runner";
      capacity = cfg.capacity;
      labels = cfg.labels;
      env_file = envFile;
      timeout = jobTimeout;
      shutdown_timeout = shutdownTimeout;
      insecure = false;
      fetch_timeout = "5s";
      fetch_interval = "2s";
    };
    container = {
      network = "";
      privileged = false;
      options = containerRuntimeOptions;
      workdir_parent = null;
      valid_volumes = [dockerSocket];
      docker_host = cfg.dockerHost;
      force_pull = false;
    };
    host.workdir_parent = "${stateDir}/host-work";
  };

  literalEnvScript = lib.concatLines (
    lib.mapAttrsToList (name: value: ''
      printf '%s=%s\n' ${lib.escapeShellArg name} ${lib.escapeShellArg value} >> "$env_tmp"
    '')
    cfg.jobEnv
  );

  secretEnvScript = lib.concatLines (
    lib.mapAttrsToList (name: key: ''
      printf '%s=' ${lib.escapeShellArg name} >> "$env_tmp"
      ${pkgs.coreutils}/bin/tr -d '\n' < ${lib.escapeShellArg (secretPath key)} >> "$env_tmp"
      printf '\n' >> "$env_tmp"
    '')
    cfg.secretEnv
  );

  secretChecksScript = lib.concatLines (
    map (key: ''
      test -s ${lib.escapeShellArg (secretPath key)}
    '')
    secretKeys
  );

  labelsWanted = lib.concatStringsSep "," cfg.labels;

  sharedBudget = resourcePolicyCfg.sharedBudget;
  # The CI units that split CI's limits when the slice is the shared budget.
  # Only units this host defines: set-property fails on a missing one.
  sharedCpuUnits =
    lib.optional isolated {
      unit = "forgejo-runner-docker.service";
      percent = sharedBudget.dockerEngine.cpuQuotaPercent;
    }
    ++ lib.optional cfg.podmanCanary.enable {
      unit = "forgejo-runner-podman.service";
      percent = sharedBudget.podmanApi.cpuQuotaPercent;
    }
    ++ lib.optional (cfg.podmanCanary.enable && cfg.podmanCanary.nixCache.enable) {
      unit = "forgejo-nix-cache-fill.service";
      percent = sharedBudget.nixCacheFillCpuQuotaPercent;
    };
  processorCount = ''
    set -euo pipefail

    getconf_command="''${FORGEJO_RUNNER_GETCONF:-getconf}"
    systemctl_command="''${FORGEJO_RUNNER_SYSTEMCTL:-systemctl}"
    online_processors="$("$getconf_command" _NPROCESSORS_ONLN)"

    case "$online_processors" in
      "" | *[!0-9]*)
        echo "getconf returned an invalid online processor count: $online_processors" >&2
        exit 1
        ;;
    esac
    if ((online_processors < 1)); then
      echo "getconf returned no online processors" >&2
      exit 1
    fi

  '';
  resourcePolicyApply = pkgs.writeShellApplication {
    name = "forgejo-runner-resource-policy-apply";
    runtimeInputs = [
      pkgs.glibc.bin
      pkgs.systemd
    ];
    text =
      processorCount
      + (
        if sharedBudget.enable
        then
          # The slice also holds the nix-daemon, so it carries no CPU ceiling
          # (an empty value clears one set before); each CI unit gets its
          # share of CI's ceiling instead. A loaded unit keeps the runtime
          # value across its restarts, and an active one takes it at once.
          ''
            "$systemctl_command" set-property --runtime forgejobuilds.slice CPUQuota=
          ''
          + lib.concatMapStrings (entry: ''
            "$systemctl_command" set-property --runtime ${entry.unit} \
              "CPUQuota=$((online_processors * ${toString entry.percent}))%"
          '')
          sharedCpuUnits
        else
          # Clear the CI units' own shares, which a host that ran the
          # shared budget keeps until reboot, so they share the slice's
          # ceiling again.
          lib.concatMapStrings (entry: ''
            "$systemctl_command" set-property --runtime ${entry.unit} CPUQuota=
          '')
          sharedCpuUnits
          + ''
            quota_percent=$((online_processors * ${toString resourcePolicyCfg.cpuQuotaPercent}))
            exec "$systemctl_command" set-property --runtime forgejobuilds.slice \
              "CPUQuota=''${quota_percent}%"
          ''
      );
  };
  # One unit's share of CI's memory limits, set in its serviceConfig.
  sharedMemoryOption = name: high: max: {
    memoryHigh = lib.mkOption {
      type = lib.types.str;
      example = high;
      description = "Memory throttling threshold of the ${name}, its share of CI's memoryHigh.";
    };
    memoryMax = lib.mkOption {
      type = lib.types.str;
      example = max;
      description = "Hard memory limit of the ${name}, its share of CI's memoryMax.";
    };
  };
  sharedCpuOption = name:
    lib.mkOption {
      type = lib.types.ints.between 1 100;
      description = "CPU ceiling of the ${name} as a percentage of the online processors, its share of cpuQuotaPercent.";
    };

  cachePressurePrune = pkgs.writeShellApplication {
    name = "forgejo-runner-cache-pressure-prune";
    runtimeInputs = with pkgs; [
      coreutils
      docker
      gawk
      util-linux
    ];
    text = ''
      set -euo pipefail

      read -r filesystem_bytes used_percent < <(
        df --block-size=1 --output=size,pcent ${lib.escapeShellArg cfg.cachePressure.mountPoint} |
          awk 'NR == 2 { gsub(/%/, "", $2); print $1, $2 }'
      )

      if (( used_percent < ${toString cfg.cachePressure.triggerPercent} )); then
        exit 0
      fi

      target_free_bytes=$((filesystem_bytes * ${toString cfg.cachePressure.targetFreePercent} / 100))
      prune_args=(
        --all
        --force
        --min-free-space "''${target_free_bytes}B"
        --reserved-space ${lib.escapeShellArg cfg.cachePressure.reservedCacheSpace}
      )

      if (( used_percent < ${toString cfg.cachePressure.criticalPercent} )); then
        prune_args+=(--filter ${lib.escapeShellArg "until=${cfg.cachePressure.minUnusedAge}"})
        policy="cache unused for at least ${cfg.cachePressure.minUnusedAge}"
      else
        policy="all unused cache"
      fi

      logger -t forgejo-runner-cache-pressure-prune \
        "${cfg.cachePressure.mountPoint} is ''${used_percent}% full; pruning $policy toward ${toString cfg.cachePressure.targetFreePercent}% free"

      docker builder prune "''${prune_args[@]}"
    '';
  };
  registerFromFile = pkgs.writeShellApplication {
    name = "forgejo-runner-register-from-file";
    runtimeInputs = [pkgs.coreutils];
    text = builtins.readFile ./register-from-file.sh;
  };
in {
  imports = [
    ./state-directory.nix
    ./runner-hold.nix
    ./runner-restart.nix
    ./podman-store-reset.nix
    ./podman-storage.nix
    ./docker-storage.nix
    ./isolated-docker.nix
    ./podman-canary.nix
    ./nix-cache.nix
    ./orphan-monitor.nix
    ../game-signal/default.nix
    ../nixfleet-boot-check/default.nix
    ../storage-health-monitor/default.nix
  ];

  options.services.forgejo-actions-runner = {
    # The host's CI switch: off removes every runner, Docker and Podman, with
    # the engines, timers, checks and alerts that serve them, and keeps their
    # state on disk, so turning it on again needs no new registration.
    enable = lib.mkEnableOption "the native Forgejo Actions runners of this host";

    package = lib.mkPackageOption pkgs "forgejo-runner" {};

    name = lib.mkOption {
      type = lib.types.str;
      default = "${config.networking.hostName}-docker";
      description = "Runner name registered with Forgejo, host-engine (ADR-0041).";
    };

    url = lib.mkOption {
      type = lib.types.str;
      default = "https://git.alc.xyz";
      description = "Forgejo instance URL.";
    };

    capacity = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1;
      description = "Maximum number of concurrent jobs accepted by this runner.";
    };

    jobTimeoutSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3600;
      readOnly = true;
      description = "How long a job may run before its runner cancels it.";
    };

    shutdownTimeoutSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3600;
      description = ''
        How long a stopping runner, Docker or Podman, waits for its running
        jobs before it cancels them. A runner stops for a hold, a Podman store
        reset, a restart or shutdown.
      '';
    };

    labels = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = "Forgejo runner labels and execution backends.";
    };

    logLevel = lib.mkOption {
      type = lib.types.enum [
        "trace"
        "debug"
        "info"
        "warn"
        "error"
        "fatal"
      ];
      default = "info";
    };

    dockerHost = lib.mkOption {
      type = lib.types.str;
      default =
        if isolated
        then "unix:///run/forgejo-docker/docker.sock"
        else "unix:///var/run/docker.sock";
    };

    containerOptions = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      example = ["--cpu-shares=512"];
      description = ''
        Additional Docker run options applied to every job, step, and service
        container created by Forgejo Runner. Containers created through the
        mounted Docker socket do not inherit these options.
      '';
    };

    registryMirror = lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "[A-Za-z0-9.-]+(:[0-9]+)?");
      default = null;
      example = "registry-cache.example.org";
      description = ''
        Host of an HTTPS pull-through cache that serves docker.io
        repositories at its root. The dedicated runner engines, the isolated
        Docker daemon and the Podman API, try it first for docker.io images
        and fall back to docker.io when it is unreachable or lacks the image.
        A cache that fails partway through a pull, after serving the image
        index, can still fail that pull in Podman. Builders
        that jobs create, such as Buildx docker-container builders, use their
        own registry configuration. null pulls from docker.io directly.
      '';
    };

    registryMirrorCaFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        PEM CA certificate that the dedicated runner engines trust for the
        registryMirror host only, through their per-host certs.d directories.
        The system trust store is unchanged. null verifies the mirror against
        the system trust store.
      '';
    };

    resourcePolicy = {
      enable = lib.mkEnableOption "aggregate resource controls for Forgejo-created containers";

      cpuQuotaPercent = lib.mkOption {
        type = lib.types.ints.between 1 100;
        default = 50;
        description = ''
          Maximum aggregate CPU use as a percentage of the host's online
          logical processors. The systemd CPUQuota value is calculated when
          the runner starts so host processor counts stay out of configuration.
        '';
      };

      cpuWeight = lib.mkOption {
        type = lib.types.ints.between 1 10000;
        default = 10;
        description = "CPU scheduling weight used when the host is contended.";
      };

      ioWeight = lib.mkOption {
        type = lib.types.ints.between 1 10000;
        default = 10;
        description = ''
          Best-effort I/O scheduling weight. Buffered writeback requires
          filesystem cgroup-writeback support, which ZFS does not provide.
        '';
      };

      memoryHigh = lib.mkOption {
        type = lib.types.str;
        default = "40%";
        description = "Aggregate memory throttling threshold for runner containers.";
      };

      memoryMax = lib.mkOption {
        type = lib.types.str;
        default = "50%";
        description = "Aggregate hard memory limit for runner containers.";
      };

      sharedBudget = {
        enable = lib.mkEnableOption ''
          one memory budget for the host's Nix daemon and its CI: the CI
          slice's own limits become sharedBudget.memoryMax, and
          nix-daemon.service runs in its child slice
          forgejobuilds-nixdaemon.slice, without CI's CPU ceiling. The CI
          units keep their paths directly in forgejobuilds.slice, and CI's
          memoryHigh, memoryMax and cpuQuotaPercent are split across them,
          since the slice can no longer carry them
        '';
        memoryMax = lib.mkOption {
          type = lib.types.str;
          example = "77%";
          description = "Hard memory limit of forgejobuilds.slice, shared by the Nix daemon's builds and CI.";
        };
        podmanApi =
          sharedMemoryOption "Podman API, which holds the RAM scratch and the pool jobs" "59%" "61%"
          // {cpuQuotaPercent = sharedCpuOption "Podman API";};
        dockerEngine =
          sharedMemoryOption "Docker engine and its job" "2%" "3%"
          // {cpuQuotaPercent = sharedCpuOption "Docker engine";};
        nixCacheFillCpuQuotaPercent = sharedCpuOption "Nix store filler, whose memory has its own cap";
      };
    };

    secretsFile = lib.mkOption {
      type = lib.types.path;
      default = inputs.nix-secrets.secrets.files.integrations.forgejoRunner;
      description = "SOPS file containing Forgejo runner registration and job environment secrets.";
    };

    jobEnv = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = {};
      description = "Literal environment values written to the runner job env file.";
    };

    secretEnv = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = {};
      description = "Mapping from job env variable names to keys in the runner SOPS file.";
    };

    extraPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = with pkgs; [
        bash
        coreutils
        curl
        docker
        git
        gnugrep
        gnused
        gawk
      ];
      description = "Packages available to the runner process and explicit host-label jobs.";
    };

    cachePressure = {
      enable =
        lib.mkEnableOption "disk-pressure-aware Docker build-cache pruning"
        // {
          default = true;
        };

      mountPoint = lib.mkOption {
        type = lib.types.str;
        default = "/";
        description = "Filesystem whose usage triggers build-cache pruning.";
      };

      triggerPercent = lib.mkOption {
        type = lib.types.ints.between 1 99;
        default = 70;
        description = "Used-space percentage at which unused build cache is pruned.";
      };

      criticalPercent = lib.mkOption {
        type = lib.types.ints.between 1 99;
        default = 80;
        description = "Used-space percentage at which all unused build cache may be pruned regardless of age.";
      };

      minUnusedAge = lib.mkOption {
        type = lib.types.str;
        default = "48h";
        description = "Minimum cache age eligible for pruning below the critical threshold.";
      };

      targetFreePercent = lib.mkOption {
        type = lib.types.ints.between 1 99;
        default = 40;
        description = "Free-space percentage requested from BuildKit after pruning starts.";
      };

      reservedCacheSpace = lib.mkOption {
        type = lib.types.str;
        default = "10GB";
        description = "Minimum BuildKit cache space retained during pressure pruning.";
      };

      interval = lib.mkOption {
        type = lib.types.str;
        default = "15m";
        description = "Interval between inexpensive filesystem pressure checks.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    services.forgejo-actions-runner.containerOptions = lib.mkIf (resourcePolicyCfg.enable && !isolated) (lib.mkBefore [
      "--cgroup-parent=forgejobuilds.slice"
    ]);

    assertions = [
      {
        assertion = cfg.labels != [];
        message = "services.forgejo-actions-runner.labels must not be empty.";
      }
      {
        assertion = cfg.registryMirrorCaFile == null || cfg.registryMirror != null;
        message = "services.forgejo-actions-runner.registryMirrorCaFile requires registryMirror.";
      }
      {
        assertion = isolated || config.virtualisation.docker.enable;
        message = "services.forgejo-actions-runner requires Docker for docker:// labels.";
      }
      {
        assertion = cfg.cachePressure.targetFreePercent > 100 - cfg.cachePressure.triggerPercent;
        message = "services.forgejo-actions-runner.cachePressure.targetFreePercent must provide hysteresis beyond the trigger.";
      }
      {
        assertion = cfg.cachePressure.criticalPercent > cfg.cachePressure.triggerPercent;
        message = "services.forgejo-actions-runner.cachePressure.criticalPercent must exceed triggerPercent.";
      }
      {
        # The units' shares together stay within CI's own ceiling, as the
        # slice's single ceiling did.
        assertion = sharedBudget.enable -> resourcePolicyCfg.enable && isolated && lib.foldl' (sum: entry: sum + entry.percent) 0 sharedCpuUnits <= resourcePolicyCfg.cpuQuotaPercent;
        message = "services.forgejo-actions-runner.resourcePolicy.sharedBudget needs the isolated engines, and its units' CPU shares must not exceed cpuQuotaPercent.";
      }
    ];

    users.groups.forgejo-runner = {};
    users.users.forgejo-runner = {
      isSystemUser = true;
      group = "forgejo-runner";
      extraGroups = lib.optional (!isolated) "docker";
    };

    # A shared host daemon may also own application and rollback images. Keep
    # one week of runner build cache and leave image lifecycle to its consumer.
    systemd.services.forgejo-runner-cache-prune = lib.mkIf (!isolated) {
      description = "Prune old unused Forgejo runner build cache";
      environment.DOCKER_HOST = cfg.dockerHost;
      after = [dockerService];
      requires = [dockerService];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.docker}/bin/docker builder prune --all --force --filter=until=168h --reserved-space ${lib.escapeShellArg cfg.cachePressure.reservedCacheSpace}";
      };
    };
    systemd.timers.forgejo-runner-cache-prune = lib.mkIf (!isolated) {
      wantedBy = ["timers.target"];
      timerConfig = {
        OnCalendar = "weekly";
        RandomizedDelaySec = "6h";
        Persistent = true;
      };
    };
    virtualisation.docker.daemon.settings."exec-opts" = lib.mkIf (resourcePolicyCfg.enable && !isolated) [
      "native.cgroupdriver=systemd"
    ];

    systemd.services.forgejo-runner-cache-pressure-prune = lib.mkIf cfg.cachePressure.enable {
      description = "Prune Forgejo runner build cache under disk pressure";
      environment.DOCKER_HOST = cfg.dockerHost;
      after = [dockerService];
      requires = [dockerService];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe cachePressurePrune;
      };
    };

    systemd.slices.forgejobuilds = lib.mkIf resourcePolicyCfg.enable {
      description = "Aggregate Forgejo Actions build resources";
      sliceConfig =
        {
          CPUWeight = resourcePolicyCfg.cpuWeight;
          IOWeight = resourcePolicyCfg.ioWeight;
        }
        // (
          if sharedBudget.enable
          then {MemoryMax = sharedBudget.memoryMax;}
          else {
            MemoryHigh = resourcePolicyCfg.memoryHigh;
            MemoryMax = resourcePolicyCfg.memoryMax;
          }
        );
    };

    # The daemon serves deploys, local builds and remote build clients. Its
    # child slice has default weights inside the shared budget and no CPU
    # ceiling. A switch restarts the daemon into it, whose ExecStartPre also
    # moves CI's CPU ceiling from the slice onto the CI units at once; it
    # ignores a failure, so it can never keep the daemon from starting.
    systemd.slices.forgejobuilds-nixdaemon = lib.mkIf sharedBudget.enable {
      description = "Nix daemon builds inside the shared Forgejo build budget";
    };
    systemd.services.nix-daemon.serviceConfig = lib.mkIf sharedBudget.enable {
      Slice = "forgejobuilds-nixdaemon.slice";
      ExecStartPre = ["-+${lib.getExe resourcePolicyApply}"];
    };

    systemd.services.forgejo-runner-resource-policy = lib.mkIf resourcePolicyCfg.enable {
      description = "Apply host-relative Forgejo runner resource limits";
      restartIfChanged = !isolated;
      requires = ["forgejobuilds.slice"];
      after = ["forgejobuilds.slice"];
      before = ["forgejo-actions-runner.service"];
      partOf = lib.optional (!isolated) "forgejo-actions-runner.service";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = lib.getExe resourcePolicyApply;
      };
    };

    systemd.timers.forgejo-runner-cache-pressure-prune = lib.mkIf cfg.cachePressure.enable {
      description = "Check Forgejo runner build-cache disk pressure";
      wantedBy = ["timers.target"];
      timerConfig = {
        OnBootSec = "10m";
        OnUnitActiveSec = cfg.cachePressure.interval;
        RandomizedDelaySec = "2m";
        Persistent = true;
      };
    };

    # The isolated runners take their hold markers from the runner hold.
    services.nixfleet-boot-check.runnerUnits = lib.mkIf (!isolated) [
      {
        unit = "forgejo-actions-runner.service";
        holdMarkerDirectory = null;
      }
    ];

    sops.secrets = lib.listToAttrs (
      map (key: {
        name = secretName key;
        value = {
          sopsFile = cfg.secretsFile;
          key = key;
          path = secretPath key;
          owner = "forgejo-runner";
          group = "forgejo-runner";
          mode = "0400";
          # The isolated runner may be held on purpose. Apply rotated
          # credentials at its next planned start.
          restartUnits = lib.optional (!isolated) "forgejo-actions-runner.service";
        };
      })
      secretKeys
    );

    systemd.services.forgejo-actions-runner = {
      description = "Forgejo Actions Runner (${cfg.name})";
      wants = ["network-online.target"];
      after =
        [
          "network-online.target"
          dockerService
        ]
        ++ lib.optionals resourcePolicyCfg.enable ["forgejo-runner-resource-policy.service"];
      requires =
        [
          dockerService
        ]
        ++ lib.optionals resourcePolicyCfg.enable ["forgejo-runner-resource-policy.service"];
      wantedBy = ["multi-user.target"];
      path = [cfg.package] ++ cfg.extraPackages;
      environment = {
        HOME = stateDir;
        DOCKER_HOST = cfg.dockerHost;
      };
      serviceConfig = {
        User = "forgejo-runner";
        Group = "forgejo-runner";
        SupplementaryGroups = lib.optional (!isolated) "docker";
        WorkingDirectory = stateDir;
        RuntimeDirectory = "forgejo-runner";
        RuntimeDirectoryMode = "0750";
        Restart = "on-failure";
        RestartSec = "5s";
        TimeoutStartSec = "90s";
        TimeoutStopSec = serviceStopTimeout;
        NoNewPrivileges = true;
      };
      preStart = ''
        set -euo pipefail

        test -S ${lib.escapeShellArg dockerSocket}
        docker version --format '{{.Server.Version}}' >/dev/null
        ${secretChecksScript}

        install -d -m 0750 ${lib.escapeShellArg stateDir}
        env_tmp="$(mktemp ${lib.escapeShellArg runtimeDir}/env.XXXXXX)"
        chmod 0600 "$env_tmp"
        ${literalEnvScript}
        ${secretEnvScript}
        mv "$env_tmp" ${lib.escapeShellArg envFile}

        ${lib.getExe registerFromFile} \
          ${lib.getExe cfg.package} \
          ${runnerConfig} \
          ${lib.escapeShellArg "${stateDir}/.runner"} \
          ${lib.escapeShellArg nameFile} \
          ${lib.escapeShellArg cfg.url} \
          ${lib.escapeShellArg cfg.name} \
          ${lib.escapeShellArg labelsWanted} \
          < ${lib.escapeShellArg (secretPath "runner_token")}
      '';
      script = ''
        exec forgejo-runner daemon --config ${runnerConfig}
      '';
    };
  };
}
