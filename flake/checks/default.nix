{
  self,
  inputs,
  pkgs,
}: let
  lib = pkgs.lib;
  src = lib.cleanSource ../..;
  inventory = import ../../inventory.nix;
  workspaceSystems = lib.unique (map (host: host.system) (
    lib.filter (host: inventory.roles.${host.role}.sourceWorkspace or false) (lib.attrValues inventory.hosts)
  ));
  hasWorkspaceConsumers = builtins.elem pkgs.stdenv.hostPlatform.system workspaceSystems;

  # Runner hosts whose CI runners are turned off, with
  # services.forgejo-actions-runner.enable = false in the host's
  # configuration. The runner contracts fail for any other host left off, and
  # for a host listed here whose runners are on again.
  runnersAllowedOff = [];
  runnersEnabled = host: host.config.services.forgejo-actions-runner.enable;
  withRunners = enable: host:
    if runnersEnabled host == enable
    then host
    else host.extendModules {modules = [{services.forgejo-actions-runner.enable = lib.mkForce enable;}];};
  configuredRunnerHosts = {
    inherit
      (self.nixosConfigurations)
      nex
      nux
      xev
      xyz
      ;
  };
  # The contracts check every host's runners as configured for when they are
  # on, so turning a host's runners off neither breaks nor hides a check.
  runnerHosts = lib.mapAttrs (_: withRunners true) configuredRunnerHosts;

  # The k3s servers with the cluster on and off, whichever they are configured
  # for, so that stopping it neither breaks nor hides a check.
  withK3s = enable: host:
    host.extendModules {
      modules = [
        {
          k3s.enable = lib.mkForce enable;
          k3s.stopped.enable = lib.mkForce (!enable);
        }
      ];
    };
  k3sServers = {inherit (self.nixosConfigurations) nex nux xev;};
  k3sHosts = lib.mapAttrs (_: withK3s true) k3sServers;
  stoppedK3sHosts = lib.mapAttrs (_: withK3s false) k3sServers;

  mkRepoCheck = name: nativeBuildInputs: command:
    pkgs.runCommand name {inherit nativeBuildInputs src;} ''
      cp -R "$src" source
      chmod -R u+w source
      cd source
      ${command}
      touch "$out"
    '';
in {
  netbird-https-contract =
    if pkgs.stdenv.hostPlatform.isLinux
    then import ./netbird-https.nix {inherit inputs pkgs;}
    else pkgs.runCommand "netbird-https-linux-only" {} "touch $out";
  isolated-agent-contract = import ./isolated-agent.nix {inherit inputs pkgs;};
  runtime-storage-identity-contract = mkRepoCheck "runtime-storage-identity-contract" [pkgs.bash pkgs.coreutils] ''
    bash scripts/checks/test-runtime-storage-check.sh modules/nixos/services/forgejo-actions-runner/runtime-storage-check.sh
  '';
  git-identity-configuration-contract = import ./git-identity.nix {inherit lib pkgs;};
  package-pins-contract = import ./package-pins.nix {inherit lib pkgs;};

  k3s-self-fence-contract = mkRepoCheck "k3s-self-fence-contract" [pkgs.python3] ''
    python3 modules/nixos/virtualisation/k3s/test-self-fence.py
  '';

  freelens-kubeconfig-sync-contract = mkRepoCheck "freelens-kubeconfig-sync-contract" [pkgs.python3] ''
    python3 modules/home-manager/programs/kubernetes/test-freelens-sync.py
  '';

  kubeswitch-explicit-kubeconfig-contract = let
    emptyConfig = pkgs.writeText "kubeswitch-test-empty-config.yaml" ''
      kind: SwitchConfig
      version: v1alpha1
      kubeconfigStores: []
    '';
  in
    mkRepoCheck "kubeswitch-explicit-kubeconfig-contract" [pkgs.kubectl pkgs.kubeswitch pkgs.ripgrep] ''
      test_home="$TMPDIR/home"
      mkdir -p "$test_home/.kube"

      kubectl --kubeconfig "$test_home/.kube/config" \
        config set-cluster implicit --server=https://implicit.invalid >/dev/null
      kubectl --kubeconfig "$test_home/.kube/config" \
        config set-context implicit --cluster=implicit >/dev/null
      kubectl --kubeconfig "$test_home/explicit" \
        config set-cluster explicit --server=https://explicit.invalid >/dev/null
      kubectl --kubeconfig "$test_home/explicit" \
        config set-context explicit --cluster=explicit >/dev/null

      output="$(HOME="$test_home" KUBECONFIG="$test_home/explicit" \
        switcher --config-path ${emptyConfig} --kubeconfig-path "" list-contexts)"
      printf '%s\n' "$output" | rg -x explicit
      if printf '%s\n' "$output" | rg -x implicit; then
        exit 1
      fi

      test "$(rg -F --count -- '--kubeconfig-path ""' \
        modules/home-manager/programs/kubernetes/default.nix)" -eq 2
    '';

  configuration-evaluation = (import ./configurations.nix {inherit self pkgs;}).configuration-evaluation;
  configuration-evaluation-contract = assert import ./configurations-test.nix;
    pkgs.runCommand "configuration-evaluation-contract" {} ''
      touch "$out"
    '';

  secrets-source-isolation = assert import ./secrets-source-isolation.nix {
    inherit lib;
    secretsSource = inputs.nix-secrets.outPath;
    configurations = {
      nixos = self.nixosConfigurations;
      home = self.homeConfigurations;
      darwin = self.darwinConfigurations;
    };
  };
    pkgs.runCommand "secrets-source-isolation" {} ''
      touch "$out"
    '';
  secrets-source-isolation-contract = assert import ./secrets-source-isolation-test.nix {inherit lib;};
    pkgs.runCommand "secrets-source-isolation-contract" {} ''
      touch "$out"
    '';

  forge-mirror-audit-contract = assert import ./forge-mirror-audit-test.nix {inherit lib;};
    pkgs.runCommand "forge-mirror-audit-contract" {} ''
      touch "$out"
    '';

  display-device-guard-contract = import ./display-device-guard.nix {inherit lib pkgs;};

  nsswitch-hosts-contract = import ./nsswitch-hosts.nix {inherit inputs lib pkgs;};

  moonlight-endpoint-setup-contract = import ./moonlight-endpoints.nix {inherit lib pkgs;};

  home-cache-trim-contract = import ./home-cache-trim.nix {inherit lib pkgs;};
  xyz-local-backup-contract = import ./xyz-local-backup.nix {inherit lib pkgs;};
  nix-shell-temp-trim-contract = import ./nix-shell-temp-trim.nix {inherit lib pkgs;};

  credential-consent-contract = import ./credential-consent.nix {inherit lib pkgs;};

  k8s-backup-s3-interface-contract =
    if pkgs.stdenv.hostPlatform.system == "x86_64-linux"
    then import ./k8s-backup-s3.nix {inherit inputs pkgs;}
    else
      pkgs.runCommand "k8s-backup-s3-interface-contract-unsupported" {} ''
        touch "$out"
      '';

  rustfs-native-interface-contract =
    if pkgs.stdenv.hostPlatform.system == "x86_64-linux"
    then import ./rustfs-native.nix {inherit inputs pkgs;}
    else
      pkgs.runCommand "rustfs-native-interface-contract-unsupported" {} ''
        touch "$out"
      '';

  torrent-policy-interface-contract =
    if pkgs.stdenv.hostPlatform.system == "x86_64-linux"
    then import ./torrent-policy.nix {inherit inputs pkgs;}
    else
      pkgs.runCommand "torrent-policy-interface-contract-unsupported" {} ''
        touch "$out"
      '';

  k8s-api-vip-policy-contract =
    if pkgs.stdenv.hostPlatform.system == "x86_64-linux"
    then import ./k8s-api-vip-policy.nix {inherit inputs pkgs;}
    else
      pkgs.runCommand "k8s-api-vip-policy-contract-unsupported" {} ''
        touch "$out"
      '';

  k3s-stopped-contract = import ./k3s-stopped.nix {inherit lib pkgs stoppedK3sHosts;};

  k8s-api-vip-readiness = import ./k8s-api-vip-readiness.nix {inherit pkgs;};

  forgejo-docker-storage-contract = import ./forgejo-docker-storage.nix {inherit lib pkgs;};

  forgejo-runner-isolated-docker-contract = import ./forgejo-isolated-docker.nix {inherit lib pkgs;};

  forgejo-podman-canary-contract = import ./forgejo-podman-canary.nix {inherit lib pkgs;};

  forgejo-podman-store-reset-lifecycle = import ./forgejo-podman-store-reset-vm.nix {inherit pkgs;};

  forgejo-podman-scratch-lifecycle = import ./forgejo-podman-scratch-vm.nix {inherit pkgs;};

  forgejo-podman-nix-cache-lifecycle = import ./forgejo-podman-nix-cache-vm.nix {inherit pkgs;};

  forgejo-runner-hold-lifecycle = import ./forgejo-runner-hold-vm.nix {inherit pkgs;};

  forgejo-docker-retention = import ./forgejo-docker-retention.nix {inherit lib pkgs;};

  storage-health-freshness-lifecycle = import ./storage-health-freshness-vm.nix {inherit pkgs;};

  pressure-recorder-netconsole = import ./pressure-recorder-netconsole-vm.nix {inherit pkgs;};

  # xev's kernel console reaches nex. kdump stays off: nixpkgs' crash kernel
  # boots into a rescue shell and waits for an operator instead of saving a
  # dump and rebooting.
  xev-crash-capture-contract = let
    xev = self.nixosConfigurations.xev.config;
    nex = self.nixosConfigurations.nex.config;
    sender = xev.services.pressure-recorder.sender.netconsole;
    receiver = nex.services.pressure-recorder.receiver;
    source = receiver.netconsole.sources.xev;
  in
    assert sender.enable;
    assert sender.remoteAddress == receiver.listenAddress;
    assert sender.localAddress == source.address;
    assert sender.port == source.port;
    assert sender.localAddress == xev.k3s.nodeIp && sender.interface == xev.k3s.nodeInterface;
    assert builtins.elem "netconsole" xev.boot.kernelModules;
    assert builtins.elem "loglevel=7" xev.boot.kernelParams;
    assert !xev.boot.crashDump.enable;
    assert !(lib.any (lib.hasPrefix "crashkernel=") xev.boot.kernelParams);
    assert nex.systemd.sockets.netconsole-xev.socketConfig.IPAddressAllow == source.address;
    assert nex.systemd.services.netconsole-xev.serviceConfig.SyslogIdentifier == "netconsole-xev";
      pkgs.runCommand "xev-crash-capture-contract" {} ''
        touch "$out"
      '';

  forgejo-orphan-monitor-credential-isolation = import ./forgejo-orphan-monitor-vm.nix {inherit pkgs;};

  forgejo-runner-pool-contract = let
    runners = lib.mapAttrs (_: host: host.config.services.forgejo-actions-runner) runnerHosts;
    # Jobs per runner (ADR-0041, ADR-0106): every Docker runner and every
    # Podman pool runner takes one. xev, nex and nux run one pool runner, so
    # their RAM scratch is one job's limit; xyz runs two, which share its
    # scratch (ADR-0108). The xyz and xev pool runners also serve ci-fast.
    expectedCapacity = {
      xyz = 1;
      xev = 1;
      nex = 1;
      nux = 1;
    };
    expectedPoolCapacity = {
      xyz = 1;
      xev = 1;
      nex = 1;
      nux = 1;
    };
    runnerUnits = lib.mapAttrs (_: host: host.config.systemd.services.forgejo-actions-runner) runnerHosts;
    runnerStarts = lib.mapAttrs (_: unit: lib.removeSuffix " " unit.serviceConfig.ExecStart) runnerUnits;
    # Only xyz, where a game holds the runners, gives running jobs two minutes.
    expectedShutdown = {
      xyz = 120;
      xev = 3600;
      nex = 3600;
      nux = 3600;
    };
    podmanRunnerUnits = host:
      map (unit: host.config.systemd.services.${lib.removeSuffix ".service" unit})
      (lib.tail host.config.services.forgejo-actions-runner.runnerUnits);
    hasLabel = name: runner: lib.any (label: lib.hasPrefix "${name}:docker://" label) runner.labels;
    # Only xyz runs a second pool slot.
    poolUnits = host:
      ["forgejo-podman-runner.service"]
      ++ lib.optional (host == "xyz") "forgejo-podman-runner-2.service";
    poolConfigs = host:
      [runners.${host}.podmanCanary.runnerConfig]
      ++ lib.optional runners.${host}.podmanCanary.secondSlot.enable runners.${host}.podmanCanary.secondSlot.runnerConfig;
  in
    assert lib.all (host: !(runnersEnabled configuredRunnerHosts.${host}) == lib.elem host runnersAllowedOff) (lib.attrNames configuredRunnerHosts);
    assert lib.all (runner: runner.podmanStoreReset.enable && runner.runnerHold.diskSpace.enable && runner.runnerHold.alert.enable) (lib.attrValues runners);
    assert runners.xyz.runnerHold.diskSpace.path == "/" && runners.xyz.runnerHold.diskSpace.extraPaths == ["/ext4"];
    # Only xyz holds its runners for games (ADR-0106).
    assert lib.all (host: runners.${host}.runnerHold.game.enable == (host == "xyz")) (lib.attrNames runners);
    assert runnerHosts.xyz.config.services.gameSignal.enable;
    assert lib.all (host: !runnerHosts.${host}.config.services.gameSignal.enable) ["xev" "nex" "nux"];
    assert lib.all (host: runners.${host}.shutdownTimeoutSeconds == expectedShutdown.${host}) (lib.attrNames runners);
    assert lib.all (host: lib.all (unit: unit.serviceConfig.TimeoutStopSec == "${toString (expectedShutdown.${host} + 300)}s") ([runnerUnits.${host}] ++ podmanRunnerUnits runnerHosts.${host})) (lib.attrNames runners);
    # The pressure guard, freeze, standby and hold monitor are retired.
    assert lib.all (host: !(host.config.systemd.services ? forgejo-runner-io-pressure-guard) && !(host.config.systemd.services ? forgejo-runner-aggregate-lifecycle) && !(host.config.systemd.services ? forgejo-runner-hold-monitor) && host.config.systemd.services ? forgejo-runner-hold) (lib.attrValues runnerHosts);
    # Every unit a switch does not restart records its start for nixfleet,
    # and the restart unit is there to restart it once its running jobs finish,
    # which needs the build that can pause (ADR-0041).
    assert lib.all (runner: runner.package.pname == "forgejo-runner-cancellation" && runner.podmanCanary.package.pname == "forgejo-runner-cancellation") (lib.attrValues runners);
    assert lib.all (host: let
      services = host.config.systemd.services;
    in
      lib.all (unit: let
        service = services.${lib.removeSuffix ".service" unit};
      in
        service.environment.FORGEJO_RUNNER_PAUSE_FILE == "/run/nixfleet-runners/paused/${unit}" && service.serviceConfig.NotifyAccess == "main")
      host.config.services.forgejo-actions-runner.runnerUnits) (lib.attrValues runnerHosts);
    assert lib.all (host: let
      services = host.config.systemd.services;
      tracked = host.config.services.forgejo-actions-runner.runnerUnits ++ ["forgejo-runner-docker.service" "forgejo-runner-podman.service" "forgejo-runner-resource-policy.service"];
    in
      lib.all (unit: let
        service = services.${lib.removeSuffix ".service" unit};
      in
        !service.restartIfChanged && lib.any (lib.hasSuffix "/bin/forgejo-runner-record %n") service.serviceConfig.ExecStartPost)
      tracked
      && !services.forgejo-runner-restart.restartIfChanged
      && lib.any (package: (package.name or "") == "nixfleet-runner-status") host.config.environment.systemPackages) (lib.attrValues runnerHosts);
    assert lib.all (runner: runner.podmanStoreReset.triggerUsedPercent == 70 && runner.podmanStoreReset.maxAgeDays == 7) (lib.attrValues runners);
    assert lib.all (runner: runner.isolatedDocker.retention.enable && runner.isolatedDocker.retention.budget == "20GiB" && runner.isolatedDocker.retention.unusedAge == "48h") (lib.attrValues runners);
    # Private scheduling may stagger the times, but must not retain a weekly
    # calendar that overrides the retention policy's daily cleanup.
    assert lib.all (host: let
      calendar = host.config.systemd.timers.forgejo-runner-cache-prune.timerConfig.OnCalendar;
    in
      calendar == "daily" || builtins.match "\\*-\\*-\\* [0-9][0-9]:[0-9][0-9]:[0-9][0-9]" calendar != null) (lib.attrValues runnerHosts);
    # The LAN cache is retired, so every runner host pulls docker.io directly (#917).
    assert lib.all (runner: runner.registryMirror == null && runner.registryMirrorCaFile == null) (lib.attrValues runners);
    assert lib.all (host: !(host.config.systemd.services.forgejo-runner-podman.environment ? CONTAINERS_REGISTRIES_CONF)) (lib.attrValues runnerHosts);
    # The CA step stays: without a CA it removes the one an engine had.
    assert lib.all (host: lib.hasSuffix "-forgejo-docker-mirror-ca" host.config.systemd.services.forgejo-runner-docker.serviceConfig.ExecStartPre) (lib.attrValues runnerHosts);
    # With RAM scratch the scratch preparation follows the mirror CA setup.
    assert lib.all (host: lib.hasSuffix "-forgejo-podman-mirror-ca" (lib.head (lib.toList host.config.systemd.services.forgejo-runner-podman.serviceConfig.ExecStartPre))) (lib.attrValues runnerHosts);
    assert lib.all (runner: runner.podmanCanary.enable && runner.isolatedDocker.enable && runner.resourcePolicy.enable) (lib.attrValues runners);
    assert lib.all (host: runners.${host}.capacity == expectedCapacity.${host}) (lib.attrNames runners);
    assert lib.all (host: runners.${host}.podmanCanary.capacity == expectedPoolCapacity.${host}) (lib.attrNames runners);
    # The xyz and xev pool runners serve ci-fast in their pool slots; nex and
    # nux never serve it. The retired ci-fast standby runners stay gone
    # (ADR-0097).
    assert lib.all (host: hasLabel "ci-fast" runners.${host}.podmanCanary) ["xyz" "xev"];
    assert lib.all (host: !(hasLabel "ci-fast" runners.${host}.podmanCanary)) ["nex" "nux"];
    # Every pool runner keeps job scratch in RAM; only xyz's holds the jobs
    # that need more than the others' scratch (ADR-0108).
    assert lib.all (runner: runner.podmanCanary.scratch.enable) (lib.attrValues runners);
    assert lib.all (host: hasLabel "forgejo-podman-large" runners.${host}.podmanCanary == (host == "xyz")) (lib.attrNames runners);
    assert lib.all (host: runners.${host}.runnerUnits == ["forgejo-actions-runner.service"] ++ poolUnits host) (lib.attrNames runners);
    assert lib.all (host: runners.${host}.podmanCanary.secondSlot.enable == (host == "xyz")) (lib.attrNames runners);
    # Large jobs run one at a time: exactly one runner unit on xyz serves
    # forgejo-podman-large, and its second slot serves the other pool labels.
    assert lib.all (host:
      builtins.length (lib.filter (labels: lib.elem "forgejo-podman-large" labels) (lib.attrValues runners.${host}.runnerLabelNames))
      == (
        if host == "xyz"
        then 1
        else 0
      )) (lib.attrNames runners);
    assert runners.xyz.runnerLabelNames."forgejo-podman-runner-2.service" == ["forgejo-podman" "ci-fast"];
    assert runners.xyz.podmanCanary.secondSlot.name == "xyz-podman-2";
    assert lib.all (host: !(host.config.systemd.services ? forgejo-podman-runner-fast) && !(host.config.systemd.services ? forgejo-podman-runner-fast-standby) && !(host.config.systemd.sockets ? forgejo-podman-runner-fast-status)) (lib.attrValues runnerHosts);
    # Runners are named host-engine (ADR-0041).
    assert lib.all (host: runners.${host}.name == "${host}-docker" && runners.${host}.podmanCanary.name == "${host}-podman") (lib.attrNames runners);
    # The Docker runners carry one pool label and no aliases (#957).
    assert lib.all (runner: runner.labels == ["forgejo-docker:docker://node:20-bookworm"]) (lib.attrValues runners);
    # Every pool host keeps the CI Nix store (ADR-0109): xyz on its CI disk,
    # the cluster nodes on their NVMe /var/lib with smaller staging. Its
    # filler substitutes only from cache.nixos.org, admits only that cache's
    # signatures, and sees no credentials.
    assert lib.all (host: runners.${host}.podmanCanary.nixCache.enable) (lib.attrNames runners);
    assert lib.all (host: runnerHosts.${host}.config.systemd.services ? forgejo-nix-cache-fill) (lib.attrNames runners);
    assert lib.all (host: runners.${host}.podmanCanary.nixCache.substituters == ["https://cache.nixos.org"]) (lib.attrNames runners);
    assert lib.all (host: runners.${host}.podmanCanary.nixCache.offers.forge == "https://git.alc.xyz" && runners.${host}.podmanCanary.nixCache.offers.repos == ["alcxyz/nix-packages"]) (lib.attrNames runners);
    assert lib.all (host: runners.${host}.podmanCanary.nixCache.trustedPublicKeys == ["cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="]) (lib.attrNames runners);
    assert lib.all (host: runners.${host}.podmanCanary.nixCache.sizeCap == "30G") (lib.attrNames runners);
    assert runners.xyz.podmanCanary.nixCache.dataPath == "/ext4/ci/forgejo-nix-cache";
    assert lib.all (host: runners.${host}.podmanCanary.nixCache.dataPath == "/var/lib/forgejo-ci-nix-cache") ["xev" "nex" "nux"];
    # The filler runs in the CI slice; its staging counts in each host's
    # CI memory budget (ADR-0108).
    assert lib.all (host: runners.${host}.podmanCanary.nixCache.stageSize == "1G") (lib.attrNames runners);
    # Where the store shares the Podman store's filesystem, its floor stays
    # clear of the store reset's trigger (ADR-0105).
    assert lib.all (host: 100 - runners.${host}.podmanCanary.nixCache.minFreePercent < runners.${host}.podmanStoreReset.triggerUsedPercent) ["xyz" "nex" "nux"];
    assert lib.all (host: runners.${host}.podmanCanary.nixCache.jobVolumes == ["/run/forgejo-nix-cache/nix/store" "/run/forgejo-nix-cache/job"]) (lib.attrNames runners);
    assert lib.all (host: let unit = runnerHosts.${host}.config.systemd.services.forgejo-nix-cache-fill; in unit.serviceConfig.User == "forgejo-nix-cache" && unit.serviceConfig.CapabilityBoundingSet == "" && lib.elem "-/run/secrets" unit.serviceConfig.InaccessiblePaths && lib.elem "-/etc/nix" unit.serviceConfig.InaccessiblePaths) (lib.attrNames runners);
    # Volumes in RAM without scratch would stay on disk unnoticed, so the
    # configuration refuses them (ADR-0108).
    assert let
      noScratch = runnerHosts.xev.extendModules {
        modules = [{services.forgejo-actions-runner.podmanCanary.scratch.enable = lib.mkForce false;}];
      };
    in
      lib.any (check: !check.assertion && lib.hasInfix "scratch.volumes.enable requires scratch.enable" check.message)
      noScratch.config.assertions;
      pkgs.runCommand "forgejo-runner-pool-contract" {
        nativeBuildInputs = [pkgs.gawk pkgs.gnugrep];
      } ''
        ${lib.concatMapStringsSep "\n" (host: ''
            runner_config="$(awk '/--config/ { print $NF }' ${lib.escapeShellArg runnerStarts.${host}})"
            grep -Fxq '  timeout: 3600s' "$runner_config"
            grep -Fxq '  shutdown_timeout: ${toString expectedShutdown.${host}}s' "$runner_config"
            for pool_config in ${lib.escapeShellArgs (poolConfigs host)}; do
            grep -Fxq '  capacity: 1' "$pool_config"
            grep -Eq '^ *- /run/forgejo-podman/podman.sock$' "$pool_config"
            # Jobs may mount the API socket and the cache's store and job
            # directory, and nothing else.
            volumes=$(awk '/^  valid_volumes:/ { listed = 1; next } listed && /^  - / { print $2; next } listed { exit }' "$pool_config")
            expected_volumes=${lib.escapeShellArg (lib.concatLines (["/run/forgejo-podman/podman.sock"] ++ runners.${host}.podmanCanary.nixCache.jobVolumes))}
            if [ "$volumes"$'\n' != "$expected_volumes" ]; then
              echo "$pool_config lets jobs mount: $volumes" >&2
              exit 1
            fi
            ${
              if runners.${host}.podmanCanary.nixCache.enable
              then ''
                for volume in /run/forgejo-nix-cache/nix/store /run/forgejo-nix-cache/job; do
                  grep -Eq "^ *- $volume\$" "$pool_config"
                done
                if grep -q forgejo-nix-cache-drop "$pool_config"; then
                  echo "the pool runner lets jobs mount the drop directory" >&2
                  exit 1
                fi
              ''
              else ''
                if grep -q forgejo-nix-cache "$pool_config"; then
                  echo "a pool runner without the cache lets jobs mount it" >&2
                  exit 1
                fi
              ''
            }
            done
          '')
          (lib.attrNames runnerStarts)}
        touch "$out"
      '';

  # Turning a real host's runners off leaves a valid configuration with only
  # the move of the runner's old files. The storage a host sets aside for its
  # runners stays, since docker.service may depend on it.
  forgejo-runner-off-contract = let
    left = host: let
      inherit ((withRunners false host).config) assertions fileSystems systemd users;
      on = (withRunners true host).config;
      docker = ["docker.service" "xyz-runtime-storage-policy.service"];
      units = lib.concatMap lib.attrNames [systemd.services systemd.timers systemd.sockets systemd.slices];
    in {
      failed = map (check: check.message) (lib.filter (check: !check.assertion) assertions);
      units = lib.filter (name: builtins.match "forgejobuilds|forgejo-(actions|nix-cache|podman-runner|podman-store|runner).*" name != null) units;
      # A host can also receive Forgejo's backup, whose accounts are not the runner's.
      accounts = lib.filter (name: lib.hasPrefix "forgejo-" name && !lib.hasPrefix "forgejo-backup" name) (lib.attrNames users.users);
      changed =
        lib.filter (unit: systemd.units.${unit}.text or "" != on.systemd.units.${unit}.text or "") docker
        ++ lib.optional (lib.attrNames fileSystems != lib.attrNames on.fileSystems) "fileSystems";
    };
    expected = {
      failed = [];
      units = ["forgejo-runner-state-migration"];
      accounts = [];
      changed = [];
    };
    wrong = lib.filterAttrs (_: found: found != expected) (lib.mapAttrs (_: left) configuredRunnerHosts);
  in
    if wrong == {}
    then pkgs.runCommand "forgejo-runner-off-contract" {} ''touch "$out"''
    else throw "turning the runners off leaves: ${builtins.toJSON wrong}";

  forgejo-runner-resource-policy-contract = let
    xyz = runnerHosts.xyz.config;
    runner = xyz.services.forgejo-actions-runner;
    runnerUnit = xyz.systemd.services.forgejo-actions-runner;
    policyUnit = xyz.systemd.services.forgejo-runner-resource-policy;
    daemonUnit = xyz.systemd.services.forgejo-runner-docker;
    buildSlice = xyz.systemd.slices.forgejobuilds.sliceConfig;
    shared = runner.resourcePolicy.sharedBudget;
    services = xyz.systemd.services;
    percent = value: lib.toInt (lib.removeSuffix "%" value);
    serverConfigs = [
      runnerHosts.xev.config
      runnerHosts.nux.config
      runnerHosts.nex.config
    ];
    serverRunners = map (host: host.services.forgejo-actions-runner) serverConfigs;
    mockGetconf = pkgs.writeShellScript "mock-getconf" ''
      test "''${1:-}" = _NPROCESSORS_ONLN || exit 1
      printf '%s\n' "''${MOCK_PROCESSORS:?}"
    '';
    mockSystemctl = pkgs.writeShellScript "mock-systemctl" ''
      printf '%s\n' "$*" >> "''${FORGEJO_RUNNER_TEST_OUTPUT:?}"
    '';
    # Answers a ControlGroup query with MOCK_CGROUP, or fails with MOCK_FAIL
    # set; an inactive unit has an empty ControlGroup.
    mockShowSystemctl = pkgs.writeShellScript "mock-show-systemctl" ''
      test "$*" = "show --property=ControlGroup --value forgejo-runner-podman.service" || exit 1
      if [ -n "''${MOCK_FAIL:-}" ]; then exit 1; fi
      printf '%s\n' "''${MOCK_CGROUP:-}"
    '';
    cgroupParent = lib.getExe runner.podmanCanary.cgroupParentCommand;
    serverPolicy = (lib.head serverConfigs).systemd.services.forgejo-runner-resource-policy.serviceConfig.ExecStart;
  in
    assert runnerHosts.xev.config.services.forgejo-actions-runner.resourcePolicy.cpuQuotaPercent == 50;
    assert runnerHosts.nux.config.services.forgejo-actions-runner.resourcePolicy.cpuQuotaPercent == 75;
    assert runnerHosts.nex.config.services.forgejo-actions-runner.resourcePolicy.cpuQuotaPercent == 75;
    assert runner.resourcePolicy.enable;
    assert runner.isolatedDocker.enable;
    assert !(builtins.elem "--cgroup-parent=forgejobuilds.slice" runner.containerOptions);
    assert daemonUnit.serviceConfig.Slice == "forgejobuilds.slice";
    assert runnerUnit.serviceConfig.KillMode == "mixed";
    assert lib.all (serverRunner: serverRunner.resourcePolicy.enable && serverRunner.isolatedDocker.enable) serverRunners;
    assert lib.all (serverRunner: serverRunner.dockerHost == "unix:///run/forgejo-docker/docker.sock") serverRunners;
    assert lib.all (host: builtins.elem "forgejo-runner-docker.service" host.systemd.services.forgejo-actions-runner.requires) serverConfigs;
    assert lib.all (host: !(builtins.elem "docker.service" host.systemd.services.forgejo-actions-runner.requires)) serverConfigs;
    assert lib.all (host: host.users.users.forgejo-runner.extraGroups == []) serverConfigs;
    assert lib.all (host: host.systemd.services.forgejo-actions-runner.serviceConfig.KillMode == "mixed") serverConfigs;
    assert buildSlice.CPUWeight == 10;
    assert buildSlice.IOWeight == 10;
    # The limits hold each host's RAM scratch plus its jobs' memory
    # (ADR-0108): 16G for xyz's two pool slots, beside the nix-daemon and the
    # ARC, and 4G for one slot on the 31 GiB servers, whose cluster keeps
    # half the memory. The volumes' zram (8G on xyz, 4G on the servers) is
    # charged to no cgroup and set aside from those limits, about 12.8% of
    # each host, so CI's RAM is what it was with the volumes in the tmpfs.
    assert runner.resourcePolicy.memoryHigh == "51%";
    assert runner.resourcePolicy.memoryMax == "56%";
    assert lib.all (host: host.systemd.slices.forgejobuilds.sliceConfig.MemoryHigh == "32%" && host.systemd.slices.forgejobuilds.sliceConfig.MemoryMax == "37%") serverConfigs;
    assert lib.all (host: let
      scratch = host.services.forgejo-actions-runner.podmanCanary.scratch;
    in
      scratch.enable && scratch.size == "4G" && scratch.volumes.enable && scratch.volumes.size == "4G")
    serverConfigs;
    assert !(xyz.virtualisation.docker.daemon.settings ? "exec-opts");
    assert builtins.elem "forgejo-runner-resource-policy.service" runnerUnit.after;
    assert builtins.elem "forgejo-runner-resource-policy.service" runnerUnit.requires;
    assert builtins.elem "forgejobuilds.slice" policyUnit.after;
    assert builtins.elem "forgejobuilds.slice" policyUnit.requires;
    assert policyUnit.partOf == [];
    # On xyz the slice is one budget for CI and the nix-daemon (ADR-0108).
    # The daemon runs in its child slice, with default weights, no CPU
    # ceiling and its own caps. The CI units stay directly in the slice, so
    # their cgroup paths do not change, and split CI's own limits.
    assert shared.enable;
    assert buildSlice
    == {
      CPUWeight = 10;
      IOWeight = 10;
      MemoryMax = "64%";
    };
    assert xyz.systemd.slices.forgejobuilds-nixdaemon.sliceConfig == {};
    assert services.nix-daemon.serviceConfig.Slice == "forgejobuilds-nixdaemon.slice";
    assert services.nix-daemon.serviceConfig.MemoryMax == "40G";
    assert services.nix-daemon.serviceConfig.MemorySwapMax == "2G";
    assert services.nix-daemon.serviceConfig.OOMPolicy == "continue";
    assert services.nix-daemon.serviceConfig.ExecStartPre == ["-+${policyUnit.serviceConfig.ExecStart}"];
    assert lib.all (unit: services.${unit}.serviceConfig.Slice == "forgejobuilds.slice") ["forgejo-runner-docker" "forgejo-runner-podman" "forgejo-nix-cache-fill"];
    assert runner.podmanCanary.scratch.size == "16G";
    assert runner.podmanCanary.scratch.volumes.enable && runner.podmanCanary.scratch.volumes.size == "8G";
    assert services.forgejo-runner-podman.serviceConfig.MemoryHigh == "46%";
    assert services.forgejo-runner-podman.serviceConfig.MemoryMax == "48%";
    assert services.forgejo-runner-docker.serviceConfig.MemoryHigh == "2%";
    assert services.forgejo-runner-docker.serviceConfig.MemoryMax == "3%";
    assert services.forgejo-nix-cache-fill.serviceConfig.MemoryMax == toString (3 * 1024 * 1024 * 1024);
    # The API's throttle holds the full scratch and two pool jobs' 6 GiB
    # (28 of 62.3 GiB is 44.9%). The hard limits add up within CI's 56%,
    # the filler's 3G being under 5% of the host, and the CPU shares to its
    # 50%; CI's hard limit stays within the shared budget.
    assert percent services.forgejo-runner-podman.serviceConfig.MemoryHigh >= 45;
    assert percent services.forgejo-runner-podman.serviceConfig.MemoryMax + percent services.forgejo-runner-docker.serviceConfig.MemoryMax + 5 <= percent runner.resourcePolicy.memoryMax;
    assert percent runner.resourcePolicy.memoryMax < percent shared.memoryMax;
    assert shared.podmanApi.cpuQuotaPercent + shared.dockerEngine.cpuQuotaPercent + shared.nixCacheFillCpuQuotaPercent == runner.resourcePolicy.cpuQuotaPercent;
    # The other runner hosts keep CI's limits on the slice and their daemon
    # outside it.
    assert lib.all (host: !host.services.forgejo-actions-runner.resourcePolicy.sharedBudget.enable) serverConfigs;
    assert lib.all (host: !(host.systemd.slices ? forgejobuilds-nixdaemon) && !(host.systemd.services.nix-daemon.serviceConfig ? Slice)) serverConfigs;
    assert lib.all (host: lib.all (unit: !(host.systemd.services.${unit}.serviceConfig ? MemoryHigh)) ["forgejo-runner-docker" "forgejo-runner-podman"]) serverConfigs;
    # Jobs get the running Podman API's cgroup as their BuildKit
    # cgroup-parent, written at every Podman runner start (tested below).
    assert lib.all (host: let
      podmanRunners = lib.filter (lib.hasPrefix "forgejo-podman-runner") host.services.forgejo-actions-runner.runnerUnits;
    in
      podmanRunners
      != []
      && lib.all (unit: let
        service = host.systemd.services.${lib.removeSuffix ".service" unit};
      in
        lib.hasInfix (builtins.unsafeDiscardStringContext "${lib.getExe host.services.forgejo-actions-runner.podmanCanary.cgroupParentCommand} >> \"$env_tmp\"") (builtins.unsafeDiscardStringContext service.preStart)
        && lib.elem "forgejo-runner-podman.service" service.after)
      podmanRunners) ([xyz] ++ serverConfigs);
      pkgs.runCommand "forgejo-runner-resource-policy-contract" {} ''
        for fixture in "4 200" "5 250" "32 1600"; do
          set -- $fixture
          output="$TMPDIR/systemctl-$1"
          MOCK_PROCESSORS="$1" \
            FORGEJO_RUNNER_GETCONF=${mockGetconf} \
            FORGEJO_RUNNER_SYSTEMCTL=${mockSystemctl} \
            FORGEJO_RUNNER_TEST_OUTPUT="$output" \
            ${serverPolicy}
          # Without the shared budget the CI units' own shares are cleared,
          # in case the host ran it before, and the slice gets the ceiling.
          printf '%s\n' \
            "set-property --runtime forgejo-runner-docker.service CPUQuota=" \
            "set-property --runtime forgejo-runner-podman.service CPUQuota=" \
            "set-property --runtime forgejo-nix-cache-fill.service CPUQuota=" \
            "set-property --runtime forgejobuilds.slice CPUQuota=$2%" > "$TMPDIR/expected-$1"
          cmp "$output" "$TMPDIR/expected-$1"
        done

        # With the shared budget the slice loses its ceiling and each CI
        # unit gets its share.
        output="$TMPDIR/systemctl-shared"
        MOCK_PROCESSORS=32 \
          FORGEJO_RUNNER_GETCONF=${mockGetconf} \
          FORGEJO_RUNNER_SYSTEMCTL=${mockSystemctl} \
          FORGEJO_RUNNER_TEST_OUTPUT="$output" \
          ${policyUnit.serviceConfig.ExecStart}
        printf '%s\n' \
          "set-property --runtime forgejobuilds.slice CPUQuota=" \
          "set-property --runtime forgejo-runner-docker.service CPUQuota=224%" \
          "set-property --runtime forgejo-runner-podman.service CPUQuota=1280%" \
          "set-property --runtime forgejo-nix-cache-fill.service CPUQuota=96%" > "$TMPDIR/expected-shared"
        cmp "$output" "$TMPDIR/expected-shared"

        # A runner announces the running API's cgroup, and the long-standing
        # path only when no API runs or the query fails.
        export FORGEJO_PODMAN_SYSTEMCTL=${mockShowSystemctl}
        path=/forgejobuilds.slice/forgejo-runner-podman.service
        test "$(MOCK_CGROUP=/elsewhere.slice/forgejo-runner-podman.service ${cgroupParent})" = "FORGEJO_PODMAN_CGROUP_PARENT=/elsewhere.slice/forgejo-runner-podman.service"
        test "$(MOCK_CGROUP=$path ${cgroupParent})" = "FORGEJO_PODMAN_CGROUP_PARENT=$path"
        test "$(MOCK_CGROUP= ${cgroupParent})" = "FORGEJO_PODMAN_CGROUP_PARENT=$path"
        test "$(MOCK_CGROUP=/ ${cgroupParent})" = "FORGEJO_PODMAN_CGROUP_PARENT=$path"
        test "$(MOCK_FAIL=1 ${cgroupParent})" = "FORGEJO_PODMAN_CGROUP_PARENT=$path"

        for invalid_count in 0 invalid; do
          output="$TMPDIR/invalid-systemctl-$invalid_count"
          if MOCK_PROCESSORS="$invalid_count" \
            FORGEJO_RUNNER_GETCONF=${mockGetconf} \
            FORGEJO_RUNNER_SYSTEMCTL=${mockSystemctl} \
            FORGEJO_RUNNER_TEST_OUTPUT="$output" \
            ${serverPolicy}; then
            echo "resource policy accepted invalid processor count: $invalid_count" >&2
            exit 1
          fi
          test ! -e "$output"
        done
        touch "$out"
      '';

  forgejo-runner-registration-contract = let
    source = ../../modules/nixos/services/forgejo-actions-runner/register-from-file.sh;
    test = ./test-forgejo-runner-registration.sh;
    helper = pkgs.writeShellApplication {
      name = "forgejo-runner-register-from-file-test";
      runtimeInputs = [pkgs.coreutils];
      text = builtins.readFile source;
    };
  in
    pkgs.runCommand "forgejo-runner-registration-contract" {
      nativeBuildInputs = [pkgs.bash pkgs.coreutils pkgs.gnugrep pkgs.shellcheck];
    } ''
      shellcheck ${source} ${test}
      bash ${test} ${lib.getExe helper}
      touch "$out"
    '';
  xyz-nix-daemon-memory-contract = let
    daemon = self.nixosConfigurations.xyz.config.systemd.services.nix-daemon.serviceConfig;
  in
    assert daemon.MemoryMax == "40G";
    assert daemon.MemorySwapMax == "2G";
    assert daemon.OOMPolicy == "continue";
      pkgs.runCommand "xyz-nix-daemon-memory-contract" {} ''
        touch "$out"
      '';
  container-netns-contract = import ./container-netns.nix {inherit k3sHosts lib pkgs;};
  flannel-source-contract = import ./flannel-source.nix {inherit k3sHosts lib pkgs;};

  game-window-geometry-contract = mkRepoCheck "game-window-geometry-contract" [pkgs.bash pkgs.jq pkgs.gawk pkgs.gnused pkgs.util-linux] ''
    bash scripts/checks/test-game-window-geometry-guard.sh
  '';

  nix-format = mkRepoCheck "nix-format-check" [pkgs.treefmt pkgs.alejandra] ''
    treefmt --ci --formatters nix
  '';

  check-scripts-shellcheck = mkRepoCheck "check-scripts-shellcheck" [pkgs.shellcheck] ''
    shellcheck scripts/checks/*.sh scripts/ci/*.sh scripts/forgejo/publish-nix-packages-lock.sh scripts/ops/*.sh modules/nixos/services/wolf-streaming/browser-image/*.sh
    shellcheck --shell=bash hosts/xyz/xyz-*.sh
    # The display fragment receives target_spec and leaves external_seen for its caller.
    shellcheck --shell=bash --exclude=SC2154,SC2034 modules/nixos/services/moonlight-client/display-mode.sh
    shellcheck --shell=bash modules/nixos/services/moonlight-client/hdmi-audio.sh
    shellcheck --shell=bash users/alc/linux/xyz/desktop-scripts/{mail-workspace,close-active-window,xwayland-primary-output,dropterm-toggle}.sh
    # Check the guard with its Nix-supplied policy binding; do not execute it.
    {
      printf '%s\n' 'policies=[]'
      cat users/alc/linux/xyz/desktop-scripts/game-window-geometry-guard.sh
    } | shellcheck --shell=bash -
  '';

  check-scripts-format = mkRepoCheck "check-scripts-format" [pkgs.treefmt pkgs.shfmt] ''
    treefmt --ci --formatters shell
  '';

  wolf-image-publisher-contract = mkRepoCheck "wolf-image-publisher-contract" [pkgs.bash pkgs.coreutils pkgs.jq pkgs.ripgrep pkgs.gnused] ''
    bash scripts/checks/test-publish-wolf-images.sh
  '';

  wolf-image-context-handoff-contract = mkRepoCheck "wolf-image-context-handoff-contract" [pkgs.python3 pkgs.zstd pkgs.jq pkgs.git pkgs.ripgrep pkgs.fd pkgs.util-linux pkgs.gnutar pkgs.gawk pkgs.coreutils pkgs.bash] ''
    python3 scripts/checks/test-wolf-context-package.py
  '';

  xyz-runtime-storage-policy-contract = mkRepoCheck "xyz-runtime-storage-policy-contract" [pkgs.bash pkgs.coreutils pkgs.ripgrep pkgs.gnused] ''
    bash scripts/checks/test-xyz-runtime-storage-policy.sh hosts/xyz/xyz-runtime-storage-policy.sh
  '';

  snapshot-restic-home-cleanup-contract = mkRepoCheck "snapshot-restic-home-cleanup-contract" [pkgs.bash pkgs.coreutils pkgs.diffutils pkgs.gnugrep] ''
    bash modules/nixos/services/snapshot-restic-home/test-snapshot-cleanup.sh \
      modules/nixos/services/snapshot-restic-home/snapshot-cleanup.sh
  '';

  # A switch that changes the boot check's ignored units reruns the check
  # once through the recheck unit; the check itself never restarts.
  nixfleet-boot-check-recheck-contract = let
    host = self.nixosConfigurations.nux.config;
    check = host.systemd.services.nixfleet-boot-check;
    recheck = host.systemd.services.nixfleet-boot-check-recheck;
  in
    assert !check.restartIfChanged;
    assert recheck.restartIfChanged;
    assert builtins.elem "multi-user.target" recheck.wantedBy;
    assert recheck.serviceConfig.Type == "oneshot" && recheck.serviceConfig.RemainAfterExit;
    assert recheck.serviceConfig.RuntimeDirectoryPreserve == "yes";
    assert recheck.environment.NIXFLEET_BOOT_CHECK_IGNORED_UNITS == check.environment.NIXFLEET_BOOT_CHECK_IGNORED_UNITS;
    assert builtins.elem "forge-mirror-audit.service" host.services.nixfleet-boot-check.ignoredFailedUnits;
      mkRepoCheck "nixfleet-boot-check-recheck-contract" [pkgs.bash pkgs.coreutils pkgs.gnugrep] ''
        bash modules/nixos/services/nixfleet-boot-check/test-recheck.sh \
          modules/nixos/services/nixfleet-boot-check/recheck.sh
      '';

  storage-health-monitor-contract = let
    host = runnerHosts.xyz.config;
    monitored = host.services.storage-health-monitor.units;
    recent = builtins.filter (unit: unit.mode == "recent-success") monitored;
    holdUnits = builtins.filter (unit: unit.name == "forgejo-runner-hold.service" || unit.name == "game-signal.service") monitored;
    serviceFor = unit: host.systemd.services.${lib.removeSuffix ".service" unit.name};
  in
    # The Podman store reset first starts what a failed run stopped
    # (ADR-0105); every other recent-success unit only records its success.
    assert lib.all (unit:
      builtins.length (serviceFor unit).serviceConfig.ExecStopPost
      == (
        if unit.name == "forgejo-podman-store-reset.service"
        then 2
        else 1
      ))
    recent;
    assert lib.sort (a: b: a.name < b.name) holdUnits
    == map (name: {
      inherit name;
      mode = "active-not-degraded";
      maximumAgeSeconds = 129600;
      allowPendingFirstTimer = false;
      pendingFirstTimerMaximumAgeSeconds = 129600;
    }) ["forgejo-runner-hold.service" "game-signal.service"];
      mkRepoCheck "storage-health-monitor-contract" [pkgs.bash pkgs.coreutils pkgs.gawk pkgs.gnugrep pkgs.python3] ''
        bash modules/nixos/services/storage-health-monitor/test-storage-health-monitor.sh \
          modules/nixos/services/storage-health-monitor/record-success.sh \
          modules/nixos/services/storage-health-monitor/check-recent-success.sh \
          modules/nixos/services/storage-health-monitor/check-active-unit.sh
        python3 scripts/checks/test-first-timer-freshness.py
        python3 modules/nixos/services/storage-health-monitor/test-send-ping.py
      '';

  nix-deploy-inventory-contract = let
    config = pkgs.nix-deploy.deployConfig;
    inventoryHosts = (import ../../inventory.nix).hosts;
    expectedHosts = builtins.attrNames inventoryHosts;
    clusterHosts = builtins.filter (name: (inventoryHosts.${name}.k8sRole or null) != null) expectedHosts;
  in
    pkgs.runCommand "nix-deploy-inventory-contract" {
      nativeBuildInputs = [pkgs.jq pkgs.gnugrep];
    } ''
      jq -e --argjson hosts ${lib.escapeShellArg (builtins.toJSON expectedHosts)} \
        '.knownHosts == $hosts' ${config} >/dev/null
      # There is no Kubernetes cluster, so nixfleet must not wait for one: it
      # refuses every reboot while a cluster it was given does not answer.
      jq -e '[keys[] | select(startswith("kubernetes"))] == []' ${config} >/dev/null
      # A host with a cluster role needs the deployment gate back first
      # (ADR-0111).
      jq -ne --argjson hosts ${lib.escapeShellArg (builtins.toJSON clusterHosts)} '$hosts == []' >/dev/null
      # The home servers go one at a time, nux, which runs the forge, last.
      jq -e '[.serialGroups[].hosts | select(index("nux") != null)] == [["nex", "xev", "nux"]]' ${config} >/dev/null
      # Interactive hosts get the reboot guard, and every host a boot check.
      jq -e '(.interactiveHosts | index("xyz") != null and index("xps") != null)
        and (.interactiveHosts | index("nux") != null and index("nex") == null)
        and (.rebootGuardCommand | type == "string" and . != "")
        and .bootCheck == true' ${config} >/dev/null
      # Planned reboots run the operator's hook where it is installed, and
      # nothing where it is not.
      jq -e '.rebootHookCommand | type == "string" and contains("nixfleet-reboot-hook")' ${config} >/dev/null
      hook="$(jq -r .rebootHookCommand ${config})"
      mkdir hookbin
      PATH=$PWD/hookbin:$PATH NIXFLEET_EVENT=run-start sh -c "$hook"
      printf '#!/bin/sh\necho "$NIXFLEET_EVENT" >"$PWD/hook-ran"\n' >hookbin/nixfleet-reboot-hook
      chmod +x hookbin/nixfleet-reboot-hook
      PATH=$PWD/hookbin:$PATH NIXFLEET_EVENT=run-start sh -c "$hook"
      grep -Fxq run-start hook-ran
      # The triage agent hands the session to a T3 Code thread when T3 knows
      # the checkout, and runs Claude in the terminal otherwise.
      agent="$(jq -r '.triage.agentCommand[0]' ${config})"
      prompt='A nixfleet deploy run needs triage. Read /home/u/.local/state/nix-deploy/runs/20261107T101010.1Z-42/context.md first.'
      mkdir agentbin t3bin
      printf '#!/bin/sh\ncase "$3" in model) echo opus ;; effort) echo "''${TEST_EFFORT-high}" ;; esac\n' >agentbin/agent-role
      printf '#!/bin/sh\nprintf "%%s\\n" "$@" >"$PWD/claude-args"\n' >agentbin/claude
      printf '#!/bin/sh\ncase "$2" in\n  list) exit "''${T3_LIST_STATUS:-0}" ;;\n  start) cat >"$PWD/t3-prompt"; printf "%%s\\n" "$@" >"$PWD/t3-args"; echo thread-1 ;;\nesac\n' >t3bin/t3
      chmod +x agentbin/* t3bin/t3
      PATH=$PWD/agentbin:$PWD/t3bin:$PATH "$agent" "$prompt" >out.txt
      test ! -e claude-args
      grep -Fq thread-1 out.txt
      grep -Fxq 'nixfleet triage: 20261107T101010.1Z-42' t3-args
      grep -Fxq claudeAgent t3-args
      grep -Fxq opus t3-args
      grep -Fxq -- '--option' t3-args
      grep -Fxq 'effort=high' t3-args
      test "$(tail -n 2 t3-args | tr '\n' ' ')" = '. - '
      test "$(cat t3-prompt)" = "$prompt"
      rm t3-args
      TEST_EFFORT= PATH=$PWD/agentbin:$PWD/t3bin:$PATH "$agent" "$prompt" >out.txt
      if grep -Fxq -- '--option' t3-args; then exit 1; fi
      rm t3-args
      # A run handed over from another host is titled with its source.
      handoff='A nixfleet deploy run needs triage. Read /home/u/.local/state/nix-deploy/handoffs/mac/20261107T101010.1Z-42/context.md first. The run was recorded on mac.'
      PATH=$PWD/agentbin:$PWD/t3bin:$PATH "$agent" "$handoff" >out.txt
      grep -Fxq 'nixfleet triage: 20261107T101010.1Z-42 from mac' t3-args
      rm t3-args
      jq -e '.triage.triageHost == "xyz" and (.triage.sshHint | contains("mac-ssh-on"))' ${config} >/dev/null
      for mode in terminal no-project no-t3; do
        rm -f claude-args
        case $mode in
          terminal) PATH=$PWD/agentbin:$PWD/t3bin:$PATH NIXFLEET_TRIAGE_TERMINAL=1 "$agent" "$prompt" ;;
          no-project) PATH=$PWD/agentbin:$PWD/t3bin:$PATH T3_LIST_STATUS=1 "$agent" "$prompt" 2>/dev/null ;;
          no-t3) PATH=$PWD/agentbin:$PATH "$agent" "$prompt" ;;
        esac
        test ! -e t3-args
        test "$(cat claude-args)" = "$(printf '%s\n' --model opus --effort high "$prompt")"
      done
      # Help validates the actual generated inventory without deployment work.
      ${pkgs.nix-deploy}/bin/deploy --help >help.txt 2>error.txt && exit 1
      test ! -s error.txt
      grep -Fq 'Known hosts:' help.txt
      NIX_DEPLOY_CONFIG=/missing-inventory ${pkgs.nix-deploy}/bin/deploy --help >help.txt 2>error.txt && exit 1
      grep -Fq 'cannot read inventory' error.txt
      NIX_DEPLOY_CONFIG=/missing-inventory ${pkgs.nix-deploy}/bin/deploy --config ${config} --help >help.txt 2>error.txt && exit 1
      test ! -s error.txt
      grep -Fq 'Known hosts:' help.txt
      # nixfleet gets the same inventory through NIX_DEPLOY_CONFIG: an unknown
      # host is refused against it before any host is contacted.
      ${pkgs.nix-deploy}/bin/nixfleet --version | grep -q '^nixfleet '
      status=0
      ${pkgs.nix-deploy}/bin/nixfleet status no-such-host >/dev/null 2>error.txt || status=$?
      test "$status" = 2
      grep -Fq 'known hosts: ' error.txt
      status=0
      NIX_DEPLOY_CONFIG=/missing-inventory ${pkgs.nix-deploy}/bin/nixfleet status >/dev/null 2>error.txt || status=$?
      test "$status" != 0
      grep -Fq 'cannot read inventory' error.txt
      # nixfleet reboot reaches the Go command, which reads the inventory.
      status=0
      ${pkgs.nix-deploy}/bin/nixfleet reboot no-such-host >/dev/null 2>error.txt || status=$?
      test "$status" = 2
      grep -Fq "unknown host 'no-such-host'; known hosts: " error.txt
      # runners is nixfleet runners.
      ${pkgs.nix-deploy}/bin/runners --help >help.txt
      grep -q '^Usage: runners ' help.txt
      status=0
      ${pkgs.nix-deploy}/bin/runners no-such-host >/dev/null 2>error.txt || status=$?
      test "$status" = 2
      grep -Fq 'known hosts: ' error.txt
      touch "$out"
    '';

  update-inputs = mkRepoCheck "update-inputs" [pkgs.python3 pkgs.bash pkgs.coreutils pkgs.git pkgs.jq pkgs.shellcheck pkgs.shfmt] ''
    shellcheck scripts/update-inputs/update-dms-plugins.sh
    shfmt -d -i 2 -ci scripts/update-inputs/update-dms-plugins.sh
    python3 scripts/checks/test-update-inputs.py
  '';

  k8s-node-network-audit-contract = mkRepoCheck "k8s-node-network-audit-contract" [pkgs.bash pkgs.coreutils pkgs.gawk pkgs.gnugrep pkgs.gnused pkgs.shellcheck] ''
    shellcheck modules/nixos/virtualisation/k3s/network-audit.sh
    bash scripts/checks/test-k8s-node-network-audit.sh
  '';

  configuration-ci-contract = mkRepoCheck "configuration-ci-contract" [pkgs.python3 pkgs.bash pkgs.coreutils pkgs.gawk pkgs.git pkgs.jq pkgs.util-linux] ''
    python3 scripts/checks/test-configuration-ci.py
    python3 scripts/checks/test-commit-status.py
    python3 scripts/checks/test-local-package-promotion.py
    python3 scripts/checks/test-lock-promoted-packages.py
  '';

  podman-canary-log-contract = mkRepoCheck "podman-canary-log-contract" [pkgs.python3 pkgs.bash pkgs.coreutils] ''
    python3 scripts/checks/test-podman-canary-logs.py
  '';

  ai-package-stack-verifier-contract = mkRepoCheck "ai-package-stack-verifier-contract" [pkgs.bash pkgs.coreutils pkgs.gawk pkgs.git pkgs.gnugrep pkgs.python3 pkgs.ripgrep] ''
    publisher=scripts/forgejo/publish-nix-packages-lock.sh
    bash scripts/checks/test-ai-package-stack-verifier.sh

    grep -F 'prepare_verified_lock' "$publisher"
    grep -F 'git switch --detach "$latest_head"' "$publisher"
    grep -F 'scripts/ci/verify-ai-package-stack.sh flake.lock' "$publisher"
    grep -F 'git push origin "HEAD:refs/heads/''${BASE_BRANCH}"' "$publisher"
    grep -F 'kept advancing while the lock was published' "$publisher"
  '';

  check-t3code-preview-browser-link = mkRepoCheck "check-t3code-preview-browser-link" [pkgs.bash pkgs.coreutils pkgs.shellcheck] ''
    shellcheck modules/home-manager/services/t3code/link-preview-browser.sh scripts/checks/test-t3code-preview-browser-link.sh
    bash scripts/checks/test-t3code-preview-browser-link.sh
  '';

  tea-wrapper-contract = mkRepoCheck "tea-wrapper-contract" [pkgs.bash pkgs.coreutils pkgs.curl pkgs.diffutils pkgs.gnugrep pkgs.jq pkgs.python3 pkgs.yq-go] ''
    bash scripts/checks/test-tea-wrapper.sh
    python3 scripts/checks/test-gt-wrapper.py
  '';

  # Runs T3's own login matching against the managed gt's answers, so a T3
  # update that breaks its PR lookups fails package promotion (#704). T3 before
  # 0.1.19 is a tree of scripts and uses the login xyz's activation keeps.
  # It reads T3 from the AI stack bundle that xyz's auto-update installs.
  t3code-forgejo-login-contract = let
    homeConfiguration = self.homeConfigurations.alc-xyz;
    home = homeConfiguration.config;
    # The bindings default.nix puts before the activation script's body.
    ensureLoginHeader = [
      "tea_url=${lib.escapeShellArg home.programs.tea.url}"
      "tea_login=${lib.escapeShellArg home.programs.tea.login.name}"
      "tea_ssh_host=${lib.escapeShellArg home.programs.tea.login.sshHost}"
      "tea_config_home=.config"
    ];
    gt = lib.findFirst (package: lib.getName package == "gt") null home.home.packages;
  in
    mkRepoCheck "t3code-forgejo-login-contract" [pkgs.coreutils pkgs.diffutils pkgs.nodejs pkgs.tea pkgs.yq-go] ''
      if [ -e ${homeConfiguration.pkgs.ai-stack-upstream}/libexec/t3code/server/t3 ]; then
        echo unused >"$TMPDIR/token"
        FORGEJO_API_TOKEN_FILE="$TMPDIR/token" node scripts/checks/test-t3code-forgejo-gt.mjs \
          ${homeConfiguration.pkgs.ai-stack-upstream} ${gt}/bin/gt ${lib.escapeShellArgs [home.programs.tea.url home.programs.tea.login.sshHost]}
      else
        export HOME="$TMPDIR/home" XDG_CONFIG_HOME="$TMPDIR/config"
        {
          printf '%s\n' ${lib.escapeShellArgs ensureLoginHeader}
          cat modules/home-manager/programs/tea/ensure-login.sh
        } >"$TMPDIR/ensure-login"
        bash "$TMPDIR/ensure-login"
        tea login list --output json >"$TMPDIR/logins.json"
        node scripts/checks/test-t3code-forgejo-login.mjs ${homeConfiguration.pkgs.ai-stack-upstream} "$TMPDIR/logins.json" \
          ${lib.escapeShellArgs [home.programs.tea.login.name home.programs.tea.url home.programs.tea.login.sshHost]}
      fi
    '';

  # Producer parity tests run when building the actual consumer-selected package.
  ${
    if hasWorkspaceConsumers
    then "check-workspace-sync"
    else null
  } =
    pkgs.workspace-sync;
  ${
    if hasWorkspaceConsumers
    then "workspace-consumer-contract"
    else null
  } =
    import ./workspace-consumer.nix {inherit inputs pkgs;};

  k8s-api-vip-source-routing-contract = let
    instance = k3sHosts.xev.config.services.keepalived.vrrpInstances.k8s_api;
  in
    assert instance.virtualIps == [];
    assert lib.hasInfix "noprefixroute" instance.extraConfig;
      pkgs.runCommand "k8s-api-vip-source-routing-contract" {} ''
        touch "$out"
      '';

  xyz-xwayland-primary-output-lifecycle-contract = let
    unit = self.homeConfigurations.alc-xyz.config.xdg.configFile."systemd/user/hyprland-xwayland-primary-output.service".source;
  in
    pkgs.runCommand "xyz-xwayland-primary-output-lifecycle-contract" {nativeBuildInputs = [pkgs.gnugrep];} ''
      grep -Fx 'After=wayland-wm@hyprland.desktop.service' ${unit}
      grep -Fx 'BindsTo=wayland-wm@hyprland.desktop.service' ${unit}
      grep -Fx 'WantedBy=wayland-wm@hyprland.desktop.service' ${unit}
      if grep -Fq 'graphical-session.target' ${unit}; then
        echo "XWayland primary-output watcher still follows the generic graphical session" >&2
        exit 1
      fi
      touch "$out"
    '';

  nix-package-promotion-failure-contract = let
    home = self.homeConfigurations.alc-xyz;
    notifying =
      (home.extendModules {
        modules = [{services.nixPackagePromotion.failureNotification.command = lib.mkForce ["/test/notify" "--class" "job"];}];
      }).config;
    service = notifying.systemd.user.services.nix-package-promotion;
    failure = notifying.systemd.user.services."nix-package-promotion-failure@";
    notifier = lib.head (lib.splitString " " (lib.head failure.Service.ExecStart));
    silent =
      (home.extendModules {
        modules = [{services.nixPackagePromotion.failureNotification.command = lib.mkForce null;}];
      }).config.systemd.user.services;
  in
    assert home.config.services.nixPackagePromotion.enable;
    # A deferral (exit 75) succeeds, so it never starts the failure unit.
    assert service.Service.SuccessExitStatus == "75";
    assert service.Unit.OnFailure == "nix-package-promotion-failure@%n.service";
    assert failure.Service.ExecStart == ["${notifier} %i"];
    assert !(silent.nix-package-promotion.Unit ? OnFailure);
    assert !(silent ? "nix-package-promotion-failure@");
      pkgs.runCommand "nix-package-promotion-failure-contract" {nativeBuildInputs = [pkgs.gnugrep];} ''
        grep -F "exec /test/notify --class job \"\$1 failed. Inspect it with: journalctl --user -u \$1\"" ${notifier}
        touch "$out"
      '';

  t3code-auto-update-contract = let
    home = self.homeConfigurations.alc-xyz;
    upstreamHome = home.extendModules {
      modules = [
        {
          services.t3code.package = lib.mkForce home.config.services.t3code.package;
          # The legacy restart guard applies only without the ai-stack profile.
          services.t3code.autoUpdate.enable = lib.mkForce false;
        }
      ];
    };
    t3Unit = self.homeConfigurations.alc-xyz.config.systemd.user.services.t3code.Unit;
    bnService = home.config.systemd.user.services.t3code-bn.Service;
    unit = self.homeConfigurations.alc-xyz.config.systemd.user.services.t3code-auto-update.Unit;
    service = self.homeConfigurations.alc-xyz.config.systemd.user.services.t3code-auto-update.Service;
    timer = self.homeConfigurations.alc-xyz.config.systemd.user.timers.t3code-auto-update.Timer;
    updater = builtins.head service.ExecStart;
    guard = lib.removePrefix "run " upstreamHome.config.home.activation.t3codeRestartGuard.data;
    applyManagedUnit = self.homeConfigurations.alc-xyz.config.home.activation.t3codeApplyManagedUnit.data;
    switcher = "${lib.head (lib.filter (p: lib.hasInfix "t3code-ai-stack-switch" (toString p)) home.config.home.packages)}/bin/t3code-ai-stack-switch";
    restartNotice = "${lib.head (lib.filter (p: lib.hasInfix "t3code-restart-notice" (toString p)) home.config.home.packages)}/bin/t3code-restart-notice";
    claudeSettingsActivation = pkgs.writeText "claude-statusline-activation" home.config.home.activation.claudeStatusline.data;
    # Every instance starts through the session environment wrapper (#689).
    sessionEnvLink = lib.head (lib.splitString " " (lib.head home.config.systemd.user.services.t3code.Service.ExecStart));
    sessionEnv = home.config.home.file.${sessionEnvLink}.source;
    sessionVariables = "${home.config.home.sessionVariablesPackage}/etc/profile.d/hm-session-vars.sh";
    scheduleUnitRestart = pkgs.writeText "t3code-schedule-unit-restart" home.config.home.activation.t3codeScheduleUnitRestart.data;
    fakeT3 = version:
      pkgs.runCommand "t3code-${version}" {} ''
        mkdir -p $out/bin
        touch $out/bin/t3
      '';
    fakeStack = channel: version:
      pkgs.runCommand "ai-stack-${channel}" {} ''
        mkdir -p $out/bin
        ln -s ${fakeT3 version}/bin/t3 $out/bin/t3
      '';
  in
    assert lib.all (unit: lib.hasPrefix "${sessionEnvLink} ${home.config.home.homeDirectory}/.local/state/nix/profiles/ai-stack/bin/t3 serve " (lib.head home.config.systemd.user.services.${unit}.Service.ExecStart)) ["t3code" "t3code-bn"];
    # The units name a stable link, so rebuilding the wrapper restarts nothing.
    assert sessionEnvLink == "${home.config.home.homeDirectory}/.local/state/t3code/bin/t3code-session-env";
    assert lib.hasPrefix "/nix/store/" "${sessionEnv}";
    assert home.config.home.sessionVariables ? FORGEJO_API_TOKEN_FILE;
    assert !(home.config.home.activation ? t3codeRestartGuard);
    assert !(upstreamHome.config.home.activation ? t3codeScheduleUnitRestart);
    assert t3Unit.X-RestartIfChanged == false;
    assert lib.hasSuffix " serve --host 0.0.0.0 --port 3774 --base-dir ${home.config.home.homeDirectory}/.t3-bn" (lib.head bnService.ExecStart);
    # Every instance links the profile's preview browser into its own base
    # directory, and a failing link step never blocks the instance (ADR-0092).
    assert lib.all ({
      unit,
      baseDir,
    }: let
      pre = home.config.systemd.user.services.${unit}.Service.ExecStartPre;
    in
      lib.hasPrefix "-/nix/store/" pre
      && lib.hasSuffix "/bin/t3code-link-preview-browser ${home.config.home.homeDirectory}/.local/state/nix/profiles/ai-stack/libexec/t3code/preview-browser ${baseDir}" pre) [
      {
        unit = "t3code";
        baseDir = "${home.config.home.homeDirectory}/.t3";
      }
      {
        unit = "t3code-bn";
        baseDir = "${home.config.home.homeDirectory}/.t3-bn";
      }
    ];
    assert unit.X-RestartIfChanged == false;
    assert service.Restart == "on-failure";
    assert service.RestartForceExitStatus == "75";
    assert service.RestartPreventExitStatus == "76";
    assert timer.Persistent;
      pkgs.runCommand "t3code-auto-update-contract" {nativeBuildInputs = [pkgs.gnugrep pkgs.python3];} ''
        python3 ${../../modules/home-manager/services/t3code/test-channel-guard.py} ${lib.escapeShellArg (lib.removeSuffix "\n" guard)}
        # The restart guard counts live turns and background work in the V2
        # database (#575); the switcher's idle check is the shared entry point.
        idle_check=$(grep -oE '/nix/store/[^ ]+/bin/t3code-idle-check' ${switcher} | head -n1)
        python3 ${../../modules/home-manager/services/t3code/test-restart-guard.py} "$idle_check" ${restartNotice}
        # The wrapper reads the profile's session variables file at every start.
        grep -F ${lib.escapeShellArg "${home.config.home.profileDirectory}/etc/profile.d/hm-session-vars.sh"} ${sessionEnv}
        unit_change_check=$(grep -oE '/nix/store/[^ ]+/bin/t3code-unit-change-check' ${scheduleUnitRestart} | head -n1)
        python3 ${../../modules/home-manager/services/t3code/test-session-env.py} ${sessionEnv} "$unit_change_check" "$idle_check" ${sessionVariables} ${lib.escapeShellArgs (lib.attrNames home.config.home.sessionVariables)}
        grep -F "statev2.sqlite" "$idle_check"
        grep -F "pendingBackgroundTasks" "$idle_check"
        grep -F "t3code-record-restart" ${switcher}
        grep -F "t3code-record-restart" ${pkgs.writeText "t3code-apply-managed-unit" applyManagedUnit}
        grep -F "t3code-restart-notice" "$(grep -oE '/nix/store/[^ ]+claude-managed-settings.json' ${claudeSettingsActivation} | head -n1)"
        grep -F "package_flake_default='git+https://git.alc.xyz/alcxyz/nix-packages.git?ref=promoted'" ${updater}
        grep -F 'nix flake metadata --refresh --json "''${T3CODE_PACKAGE_FLAKE:-$package_flake_default}"' ${updater}
        if grep -F ":-'git+" ${updater}; then
          echo "Package flake default contains literal shell quotes" >&2
          exit 1
        fi
        grep -F "ai-stack-$channel" ${updater}
        # ADR-0104: the bundle is built against the system's nixpkgs, and a
        # host without it in the system registry refuses rather than drifts.
        grep -F -- '--override-input nixpkgs "path:$system_nixpkgs"' ${updater}
        grep -F -- '--override-input nixpkgs-unstable "path:$system_nixpkgs"' ${updater}
        echo '{"version":2,"flakes":[{"from":{"type":"indirect","id":"home-manager"},"to":{"type":"path","path":"/nix/store/x-source"}}]}' > no-nixpkgs.json
        for registry in missing.json no-nixpkgs.json; do
          status=0
          T3CODE_SYSTEM_REGISTRY=$PWD/$registry ${updater} > updater.log 2>&1 || status=$?
          if [[ "$status" != 76 ]] || ! grep -qF "cannot be built against the system's nixpkgs" updater.log; then
            echo "Expected exit 76 for $registry, got $status:" >&2
            cat updater.log >&2
            exit 1
          fi
        done
        if grep -F "activate" ${updater}; then
          echo "The unattended updater must not activate Home Manager" >&2
          exit 1
        fi
        # Decision logic of the profile switch, against fake bundles.
        switch() {
          local current=$1 candidate=$2
          rm -f profile
          if [[ -n "$current" ]]; then ln -s "$current" profile; fi
          status=0
          T3CODE_AI_STACK_PROFILE=$PWD/profile T3CODE_AUTO_UPDATE_DRY_RUN=1 ${switcher} "$candidate" > switch.log 2>&1 || status=$?
        }
        expect() {
          if [[ "$status" != "$1" ]] || ! grep -qF "$2" switch.log; then
            echo "Expected exit $1 with '$2', got $status:" >&2
            cat switch.log >&2
            exit 1
          fi
        }
        old=${fakeStack "upstream" "0.0.45-nightly.2"}
        new=${fakeStack "upstream" "0.0.45-nightly.10"}
        # Profiles left on a retired fork bundle may hold a higher version.
        fork=${fakeStack "fork-nightly" "0.0.46-nightly.1"}
        stable=${fakeStack "fork-stable" "0.0.46"}
        switch "$new" "$new"; expect 0 "already current"
        switch "$old" "$new"; expect 0 "would switch"
        switch "" "$new"; expect 0 "T3 none -> 0.0.45-nightly.10"
        switch "$new" "$old"; expect 76 "Refusing to downgrade"
        switch "$fork" "$old"; expect 0 "would switch"
        switch "$stable" "$old"; expect 0 "would switch"
        grep -F "T3CODE_CGROUP_FILE" ${guard}
        grep -F "t3code\\.service" ${guard}
        grep -F 'systemctl --user restart $needed' ${
          pkgs.writeText "t3code-apply-managed-unit" applyManagedUnit
        }
        grep -F 'systemctl --user try-restart t3code.service t3code-bn.service' ${switcher}
        grep -F "t3code-bn\\.service" ${guard}
        touch "$out"
      '';

  # T3's session wrapper runs the agent session commands that programs.ai
  # declares (the agent forge account #722, the agent GitHub App and the
  # pre-push hook's agent marker) after the Home Manager session variables
  # and right before T3, and none while they are off. tea follows the agent
  # forge account's token file. programs.ai's own checks test the commands.
  t3code-agent-session-contract = let
    # xyz enables the accounts privately, so both fixtures override them: off
    # with mkForce, on with a stronger priority over that.
    off = self.homeConfigurations.alc-xyz.extendModules {
      modules = [
        {
          programs.ai.agentForge.enable = lib.mkForce false;
          programs.ai.agentGithub.enable = lib.mkForce false;
          programs.ai.prReview.fastForwardRepositories = lib.mkForce [];
          services.t3code.agentSessionVariables = lib.mkForce {};
          # Both fixtures change the forge identity, so neither can run promotion jobs.
          services.weekly-promotion.enable = lib.mkForce false;
          services.rollout-revert.enable = lib.mkForce false;
        }
      ];
    };
    forge = {
      tokenFile = "/run/agent-forge-test/token";
      user = "agent-test";
      url = "https://forge.example.invalid";
      sshHost = "ssh.forge.example.invalid";
    };
    on =
      (off.extendModules {
        modules = [
          {
            # The fixture substitutes a fake forge identity, so it cannot run real updater jobs.
            services.restricted-codex-nightly.updates.enable = lib.mkForce false;
            programs.ai.agentForge = lib.mapAttrs (_: lib.mkOverride 40) (forge // {enable = true;});
            programs.ai.agentGithub = lib.mapAttrs (_: lib.mkOverride 40) {
              enable = true;
              appId = 4242;
              keyFile = "/run/agent-github-test/key.pem";
              owner = "owner-test";
            };
            programs.ai.prReview.fastForwardRepositories = lib.mkOverride 40 ["github.com/owner-test/repo"];
            services.t3code.agentSessionVariables = lib.mkOverride 40 {AGENT_SESSION_TEST_FILE = "/run/agent-session-test/token file";};
          }
        ];
      }).config;
    sessionEnvLink = lib.head (lib.splitString " " (lib.head on.systemd.user.services.t3code.Service.ExecStart));
    sessionEnv = on.home.file.${sessionEnvLink}.source;
    offSessionEnv = off.config.home.file.${sessionEnvLink}.source;
    commands = pkgs.writeText "agent-session-commands" (
      on.programs.ai.agentForge.sessionCommands
      + on.programs.ai.agentGithub.sessionCommands
      + on.programs.ai.prReview.sessionCommands
      # agentSessionVariables come last, shell-quoted.
      + "export AGENT_SESSION_TEST_FILE='/run/agent-session-test/token file'\n"
    );
    # The tea module alone, for its token file default without the session's.
    teaTokenFile = agentForge:
      (lib.evalModules {
        modules = [
          ../../modules/home-manager/programs/tea/default.nix
          {
            config._module.args.pkgs = pkgs;
            config._module.check = false;
            options.home.sessionVariables = lib.mkOption {default = {};};
            options.programs.ai.agentForge = lib.mkOption {default = agentForge;};
          }
        ];
      }).config.programs.tea.tokenFile;
  in
    assert lib.all (part: off.config.programs.ai.${part}.sessionCommands == "") ["agentForge" "agentGithub" "prReview"];
    assert lib.all (part: on.programs.ai.${part}.sessionCommands != "") ["agentForge" "agentGithub" "prReview"];
    # With the account, tea is wrapped even without a session token file.
    assert teaTokenFile (forge // {enable = true;}) == forge.tokenFile;
    assert teaTokenFile {enable = false;} == null;
      pkgs.runCommand "t3code-agent-session-contract" {nativeBuildInputs = [pkgs.python3 pkgs.gnugrep];} ''
        python3 -I - ${sessionEnv} ${commands} <<'PY'
        import sys
        wrapper, commands = (open(path).read() for path in sys.argv[1:])
        sourced = wrapper.index('. "$session_vars"')
        assert wrapper.index(commands + 'exec "$@"') > sourced, "the commands do not run after the session variables, right before T3"
        PY
        if grep -E 'GIT_CONFIG|GH_APP_|PR_REVIEW_AGENT_SESSION|AGENT_SESSION_TEST' ${offSessionEnv}; then
          echo "The session wrapper changes the agent environment while the accounts are off" >&2
          exit 1
        fi
        # The App-aware gh around the real gh-app passes through to gh
        # without the App's variables.
        HOME=$TMPDIR ${on.programs.ai.agentGithub.agentGh}/bin/gh --version | grep -q '^gh version'
        touch "$out"
      '';

  umu-apps-contract = let
    home = self.homeConfigurations.alc-xyz;
    homeConfig = home.config;
    umuConfig = homeConfig.programs.umuApps;
    umuServices = homeConfig.systemd.user.services;
    desktopEntries = homeConfig.xdg.desktopEntries;
    # Inspect the complete production scripts without building their runtime dependencies.
    renderedApplications =
      lib.mapAttrs (
        name: app:
          import ../../modules/home-manager/programs/umu-apps/application.nix {
            inherit app lib name;
            cfg = umuConfig;
            pkgs = home.pkgs;
          }
      )
      umuConfig.apps;
    battleNetUnit = umuServices.umu-app-battle-net.Unit;
    profileUnit = umuServices.umu-app-heroes-profile.Unit;
    battleNetService = umuServices.umu-app-battle-net.Service;
    profileService = umuServices.umu-app-heroes-profile.Service;
    battleNetEntry = desktopEntries.umu-battle-net;
    profileEntry = desktopEntries.umu-heroes-profile;
    battleNetRunner = builtins.head battleNetService.ExecStart;
    profileRunner = builtins.head profileService.ExecStart;
    battleNetStarter = battleNetEntry.exec;
    profileStarter = profileEntry.exec;
    battleNetRunnerText = renderedApplications.battle-net.runner.text;
    profileRunnerText = renderedApplications.heroes-profile.runner.text;
    battleNetStarterText = renderedApplications.battle-net.starter.text;
    profileStarterText = renderedApplications.heroes-profile.starter.text;
    # These fixtures contain script bytes for static inspection only. Strip their
    # dependency context, never a path used to read or execute a runtime file.
    scriptFixture = name: text:
      pkgs.writeText name (builtins.unsafeDiscardStringContext text);
    renderedScriptFixtures = lib.concatLists (lib.mapAttrsToList (name: application: [
        (scriptFixture "umu-app-${name}-run.sh" application.runner.text)
        (scriptFixture "umu-app-${name}.sh" application.starter.text)
        (scriptFixture "umu-app-${name}-steam.sh" application.steamStarter.text)
      ])
      renderedApplications);
    malformedScriptFixture = pkgs.writeText "umu-app-malformed.sh" ''
      if true; then
    '';
  in
    assert umuConfig.apps.battle-net.networkAccess;
    assert umuConfig.apps.heroes-profile.networkAccess;
    assert !(lib.hasInfix "--net --" battleNetRunnerText);
    assert !(lib.hasInfix "--net --" profileRunnerText);
    assert !umuConfig.apps.spider-man.networkAccess;
    assert !umuConfig.apps.spider-man-couch.networkAccess;
    assert !umuConfig.apps.spider-man-2.networkAccess;
    assert !umuConfig.apps.cyberpunk-2077.networkAccess;
    assert lib.all (application:
      lib.hasInfix (builtins.unsafeDiscardStringContext "exec ${lib.getExe application.runner}") application.steamStarter.text
      && !(lib.hasInfix "systemctl" application.steamStarter.text)) (lib.attrValues renderedApplications);
    assert umuConfig.apps.cyberpunk-2077.environment.WINEDLLOVERRIDES == "icuuc,icuin=n";
    assert lib.hasInfix "--user --map-current-user --net --" renderedApplications.spider-man-2.runner.text;
    assert lib.hasInfix "--user --map-current-user --net --" renderedApplications.cyberpunk-2077.runner.text;
    assert lib.hasInfix "--user --map-current-user --net --" renderedApplications.spider-man.runner.text;
    assert lib.hasInfix "--user --map-current-user --net --" renderedApplications.spider-man-couch.runner.text;
    assert !(builtins.hasAttr "umu-app-battle-net-direct-qa" umuServices);
    assert !(builtins.hasAttr "umu-app-heroes-profile-direct-qa" umuServices);
    assert battleNetUnit.X-SwitchMethod == "keep-old";
    assert profileUnit.X-SwitchMethod == "keep-old";
    assert battleNetService.Type == "exec";
    assert profileService.Type == "exec";
    assert battleNetEntry.name == "Battle.net";
    assert profileEntry.name == "Heroes Profile";
    assert builtins.match ".+-battle-net.png" battleNetEntry.icon != null;
    assert builtins.match ".+-heroes-profile.png" profileEntry.icon != null;
    assert battleNetRunner == lib.getExe renderedApplications.battle-net.runner;
    assert profileRunner == lib.getExe renderedApplications.heroes-profile.runner;
    assert battleNetStarter == lib.getExe renderedApplications.battle-net.starter;
    assert profileStarter == lib.getExe renderedApplications.heroes-profile.starter;
    assert lib.hasInfix "export GAMEID=umu-default" battleNetRunnerText;
    assert lib.hasInfix "export PROTON_VERB=waitforexitandrun" battleNetRunnerText;
    assert lib.hasInfix "prefix_in_use" battleNetRunnerText;
    assert lib.hasInfix ''"''${1:-}" = "--check-only"'' battleNetRunnerText;
    assert lib.hasInfix "GE-Proton10-4-steamcompattool" battleNetRunnerText;
    assert lib.hasInfix "export TZ=Europe/Oslo" battleNetRunnerText;
    assert lib.hasInfix "No managed window remains; restarting the stale service" battleNetStarterText;
    assert lib.hasInfix "same_prefix_companion_active" battleNetStarterText;
    assert lib.hasInfix "ActiveEnterTimestampMonotonic" battleNetStarterText;
    assert !(lib.hasInfix "No managed window remains; restarting the stale service" profileStarterText);
    assert lib.hasInfix "export PROTON_VERB=runinprefix" profileRunnerText;
    assert lib.hasInfix "GE-Proton10-4-steamcompattool" profileRunnerText;
    assert !(lib.hasInfix "gamemoderun" battleNetRunnerText);
    assert !(lib.hasInfix "gamemoderun" profileRunnerText);
      pkgs.runCommand "umu-apps-contract" {
        nativeBuildInputs = [pkgs.bash pkgs.shellcheck];
      } ''
        for script in ${lib.escapeShellArgs renderedScriptFixtures}; do
          bash -n "$script"
          shellcheck --shell=bash "$script"
        done
        if bash -n ${malformedScriptFixture} >/dev/null 2>&1; then
          echo "Bash syntax check accepted a malformed rendered launcher fixture" >&2
          exit 1
        fi
        if shellcheck --shell=bash ${malformedScriptFixture} >/dev/null 2>&1; then
          echo "ShellCheck accepted a malformed rendered launcher fixture" >&2
          exit 1
        fi
        touch "$out"
      '';

  nix-gc-retention-module-contract = let
    nixosGc = self.nixosConfigurations.xyz.config.systemd.services.nix-gc;
    nixosNix = self.nixosConfigurations.xyz.config.nix;
    darwinNix = self.darwinConfigurations.mac.config.nix;
    darwinRetention = self.darwinConfigurations.mac.config.launchd.daemons.nix-generation-retention.serviceConfig;
    darwinGc = self.darwinConfigurations.mac.config.launchd.daemons.nix-gc.serviceConfig;
  in
    assert builtins.elem "nix-generation-retention.service" nixosGc.requires;
    assert builtins.elem "nix-generation-retention.service" nixosGc.after;
    # ADR-0013: scheduled GC runs without options, so it can neither delete
    # generations (-d, including combined short flags) nor reintroduce a cap.
    assert nixosNix.gc.options == "";
    assert darwinNix.gc.options == "";
    assert nixosNix.settings.min-free > 0;
    assert nixosNix.settings.max-free > nixosNix.settings.min-free;
    assert darwinRetention.StartCalendarInterval.Weekday or null == null;
    assert darwinRetention.StartCalendarInterval.Hour == 1;
    assert darwinRetention.StartCalendarInterval.Minute == 45;
    assert darwinGc.StartCalendarInterval.Weekday or null == null;
    assert darwinGc.StartCalendarInterval.Hour == 2;
    assert darwinNix.settings.min-free > 0;
    assert darwinNix.settings.max-free > darwinNix.settings.min-free;
      pkgs.runCommand "nix-gc-retention-module-contract" {} ''
        touch "$out"
      '';

  wolf-browser-input-contract =
    mkRepoCheck "wolf-browser-input-contract" [
      pkgs.bash
      pkgs.coreutils
      pkgs.gawk
      pkgs.gnugrep
      pkgs.gnused
    ] ''
      bash scripts/checks/test-wolf-browser-input-contract.sh
    '';

  moonlight-shell-source-syntax = mkRepoCheck "moonlight-shell-source-syntax" [pkgs.python3 pkgs.bash pkgs.shellcheck] ''
    python3 scripts/checks/check-moonlight-shell-templates.py
  '';

  moonlight-input-source-syntax =
    mkRepoCheck "moonlight-input-source-syntax" [
      pkgs.libx11
      pkgs.libxcb
      pkgs.libxi
      pkgs.libxtst
      pkgs.pkg-config
      pkgs.python3
      pkgs.stdenv.cc
    ] ''
      python3 scripts/checks/test-moonlight-input-sources.py
      "$CC" -fsyntax-only -Wall -Wextra -Werror \
        $(pkg-config --cflags x11 xcb xi xtst) \
        modules/nixos/services/moonlight-client/kdeconnect-pointer-shim.c
    '';

  wolf-shell-source-syntax = mkRepoCheck "wolf-shell-source-syntax" [pkgs.python3 pkgs.bash pkgs.shellcheck] ''
    python3 scripts/checks/check-wolf-shell-templates.py
  '';

  storage-mount-contract = mkRepoCheck "storage-mount-contract" [pkgs.python3 pkgs.bash] ''
    python3 scripts/checks/test-storage-mount-contracts.py
  '';

  home-recipe-target = mkRepoCheck "home-recipe-target" [pkgs.python3 pkgs.just pkgs.bash] ''
    python3 scripts/checks/test-home-recipe-target.py
  '';

  wolf-coop-behavior = mkRepoCheck "wolf-coop-behavior" [pkgs.python3] ''
    python3 scripts/checks/test-wolf-coop-manager.py
  '';

  wolf-python-source-syntax = mkRepoCheck "wolf-python-source-syntax" [pkgs.python3] ''
    PYTHONPYCACHEPREFIX="$TMPDIR/pycache" python3 -m py_compile modules/nixos/services/wolf-streaming/*.py
  '';

  report-assets =
    mkRepoCheck "report-assets-check"
    [
      pkgs.html-tidy
    ]
    ''
      tidy -qe docs/reports/*.html
    '';

  forbid-submodule-config = mkRepoCheck "forbid-submodule-config" [] ''
    test ! -e .gitmodules
  '';

  tv-client-contract = let
    rpi0 = self.nixosConfigurations.rpi0.config;
    rpi1 = self.nixosConfigurations.rpi1.config;
    rpi2 = self.nixosConfigurations.rpi2.config;
    rpi3 = self.nixosConfigurations.rpi3.config;
    xps = self.nixosConfigurations.xps.config;
    pi3Clients = [rpi1 rpi2 rpi3];
    tvClients = [rpi0] ++ pi3Clients;
    inventory = import ../../inventory.nix;
    hasPackage = name: client:
      lib.any (package: lib.getName package == name) client.environment.systemPackages;
    hasSudoCommand = name: client:
      lib.any (rule:
        lib.any (entry: lib.hasSuffix "/bin/${name}" entry.command) rule.commands)
      client.security.sudo.extraRules;
    hasSteamLifecycle = client:
      lib.all (name: hasPackage name client && hasSudoCommand name client) [
        "steam-start"
        "steam-stop"
        "steam-wake"
      ];
    tvAudioOutput = client: client.services.moonlight-client.directDrmAudioOutputByConnector."HDMI-A-1";
  in
    assert lib.all (host: inventory.hosts.${host}.role == "tv-client") ["rpi0" "rpi1" "rpi2" "rpi3"];
    assert rpi1.services.nixbox-direct-client.streamFps == 30;
    assert rpi2.services.nixbox-direct-client.streamFps == 60;
    assert rpi3.services.nixbox-direct-client.streamFps == 60;
    assert lib.all (client: client.services.nixbox-direct-client.package.pname == "moonlight-rpi3") pi3Clients;
    assert lib.all (client: client.services.moonlight-client.defaultSessionMode == "direct-browser") tvClients;
    assert lib.all hasSteamLifecycle tvClients;
    # No media client may depend on a source checkout or operator identity to
    # start SteamHeadless; all use the forced dispatcher on xyz.
    assert lib.all hasSteamLifecycle [xps];
    assert lib.all
    (client: lib.hasInfix "/bin/steam-start" client.services.moonlight-client.streamHostStartCommand)
    (tvClients ++ [xps]);
    assert lib.all (client: client.services.bluetooth-audio-receiver.enable) tvClients;
    assert rpi0.services.bluetooth-audio-receiver.adapterName == "Nixbox Living room";
    assert rpi1.services.bluetooth-audio-receiver.adapterName == "Nixbox Bedroom";
    assert lib.all (client: builtins.elem "hostname" client.hardware.bluetooth.disabledPlugins) tvClients;
    assert tvAudioOutput rpi0 == "Living room TV";
    assert tvAudioOutput rpi1 == "Bedroom TV";
    assert rpi1.systemd.services.greetd.serviceConfig.Restart == "always";
    assert rpi1.security.sudo.wheelNeedsPassword;
    assert rpi1.users.users.alc.hashedPasswordFile != null;
      pkgs.runCommand "tv-client-contract" {} ''
        touch "$out"
      '';

  operator-home-composition-contract = let
    inventory = import ../../inventory.nix;
    homeManagerEnabled = hostAttrs: hostAttrs.homeManager or true;
    isOperator = hostAttrs:
      lib.elem "infra-admin" inventory.roles.${hostAttrs.role}.workspaceProfiles;
    homeOutputNames = hostName: hostAttrs:
      ["alc-${hostName}"]
      ++ lib.optionals (hostAttrs.platform == "darwin")
      (map (alias: "alc-${alias}") (hostAttrs.aliases or []));
    namesFor = predicate:
      lib.concatLists (
        lib.mapAttrsToList homeOutputNames (
          lib.filterAttrs (
            hostName: hostAttrs: homeManagerEnabled hostAttrs && predicate hostName hostAttrs
          )
          inventory.hosts
        )
      );
    operatorNames = namesFor (_: hostAttrs: isOperator hostAttrs);
    nonOperatorNames = namesFor (_: hostAttrs: !isOperator hostAttrs);
    operatorHomes = map (name: self.homeConfigurations.${name}) operatorNames;
    nonOperatorHomes = map (name: self.homeConfigurations.${name}) nonOperatorNames;
    forgeMirrorActivation = home: home.config.home.activation.forgejoPrimary;
    forgeMirrorActivationDependencies = [
      "linkGeneration"
      "workspaceDirs"
      "sops-nix"
    ];
    forgeMirrorSessionVariables = [
      "FORGEJO_URL"
      "FORGEJO_USER"
      "FORGEJO_SSH_HOST"
      "FORGE_MIRROR_SCAN_ROOTS_FILE"
      "FORGE_MIRROR_GITHUB_PRIMARY_REPOS_FILE"
      "FORGEJO_TOKEN_FILE"
    ];
    forgeMirrorActivationVariables = map (name: "${name}=") forgeMirrorSessionVariables;
  in
    assert lib.sort builtins.lessThan (operatorNames ++ nonOperatorNames)
    == lib.sort builtins.lessThan (builtins.attrNames self.homeConfigurations);
    assert lib.all (home: home.config.programs.work.bivrost.enable) operatorHomes;
    assert lib.all (home:
      home.config.programs.work.bivrost.package
      == null
      && builtins.elem home.pkgs.bivrost home.config.home.packages)
    operatorHomes;
    assert lib.all (home: home.config.programs.work.boards.enable) operatorHomes;
    # Work groups for backlog-inventory --scope come from the work flake,
    # on the operator homes that have the backlog tools.
    assert lib.all (home: (home.options.programs.ai or {}) ? backlog -> home.config.programs.ai.backlog.scopeFile != null) operatorHomes;
    assert lib.all (home: (home.config.programs.ai.backlog.scopeFile or null) == null) nonOperatorHomes;
    assert lib.all (home: !(home.options.programs.work ? bullet)) operatorHomes;
    assert lib.all (home: !(home.options.programs.work ? cli)) operatorHomes;
    assert lib.all (home: home.config.programs.kubernetes.managed.enable) operatorHomes;
    assert lib.all (home: builtins.elem home.pkgs.forge-mirror home.config.home.packages) operatorHomes;
    assert lib.all (home: !(home.options.programs ? work)) nonOperatorHomes;
    assert lib.all (home: !(home.config.home.activation ? forgejoPrimary)) nonOperatorHomes;
    assert lib.all (home:
      lib.all (name:
        builtins.hasAttr name home.config.home.sessionVariables
        && toString home.config.home.sessionVariables.${name} != "")
      forgeMirrorSessionVariables)
    operatorHomes;
    assert lib.all (home:
      lib.all (dependency: lib.elem dependency (forgeMirrorActivation home).after)
      forgeMirrorActivationDependencies)
    operatorHomes;
    assert lib.all (home:
      lib.all (variable: lib.hasInfix variable (forgeMirrorActivation home).data)
      forgeMirrorActivationVariables)
    operatorHomes;
    assert lib.all (home: lib.hasInfix "/bin/forge-mirror primary" (forgeMirrorActivation home).data) operatorHomes;
    assert lib.all (home: lib.hasInfix "could not update repository remotes; continuing" (forgeMirrorActivation home).data) operatorHomes;
    assert lib.all (home: !(lib.hasInfix "FORGE_MIRROR_GITHUB_PRIMARY_REPOS=" (forgeMirrorActivation home).data)) operatorHomes;
    assert lib.all (home: !(lib.hasInfix "2>/dev/null" (forgeMirrorActivation home).data)) operatorHomes;
      pkgs.runCommand "operator-home-composition-contract" {} ''
        touch "$out"
      '';

  # Grove, Canopy and paw, and the Git ext:: transport paw needs, are only on
  # the owner's workstations (users/alc/workstation-apps.nix).
  workstation-apps-contract = let
    inventory = import ../../inventory.nix;
    workstationNames =
      ["alc-xyz" "alc-mac"]
      ++ map (alias: "alc-${alias}") (inventory.hosts.mac.aliases or []);
    otherNames = lib.subtractLists workstationNames (builtins.attrNames self.homeConfigurations);
    appNames = ["grove" "canopy" "paw"];
    installedNames = home: map (p: (builtins.parseDrvName p.name).name) home.config.home.packages;
    extAllow = home: home.config.programs.git.settings.protocol.ext.allow or null;
  in
    assert lib.all (name: builtins.hasAttr name self.homeConfigurations) workstationNames;
    assert lib.all (name: let
      home = self.homeConfigurations.${name};
    in
      lib.all (app: builtins.elem app (installedNames home)) appNames && extAllow home == "user")
    workstationNames;
    assert lib.all (name: let
      home = self.homeConfigurations.${name};
    in
      !(lib.any (app: builtins.elem app (installedNames home)) appNames) && extAllow home == null)
    otherNames;
      pkgs.runCommand "workstation-apps-contract" {} ''
        touch "$out"
      '';
}
