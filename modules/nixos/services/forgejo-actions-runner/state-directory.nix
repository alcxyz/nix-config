# The Docker runner's state directory, and the move of its files out of the
# directory it used first, the default one of a Forgejo server (ADR-0041).
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.forgejo-actions-runner;
  migrationUnit = "forgejo-runner-state-migration.service";
  migrate = pkgs.writeShellApplication {
    name = "forgejo-runner-state-migration";
    runtimeInputs = with pkgs; [coreutils systemd];
    text = builtins.readFile ./runner-state-migration.sh;
  };
in {
  options.services.forgejo-actions-runner.stateDir = lib.mkOption {
    type = lib.types.str;
    default = "/var/lib/forgejo-actions-runner";
    readOnly = true;
    internal = true;
    description = "Home and state directory of the Docker runner: its registration, action cache and host work directory.";
  };

  config = lib.mkMerge [
    {
      # Also on a host whose runners are off, so that turning them off frees
      # the old directory too. A switch starts the unit; without the old
      # directory it does nothing.
      systemd.services.forgejo-runner-state-migration = {
        description = "Move the Forgejo runner's state to its own directory";
        wantedBy = ["multi-user.target"];
        before = ["forgejo-actions-runner.service"];
        unitConfig.ConditionPathExists = "/var/lib/forgejo/runner";
        environment = {
          NEW_STATE_DIR = cfg.stateDir;
          RUNNER_ACCOUNT = "forgejo-runner";
          RUNNER_UNIT = "forgejo-actions-runner.service";
        };
        # Not RemainAfterExit: every runner start runs it again, since a
        # switch leaves the running runner and its files alone.
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe migrate;
        };
      };
    }
    (lib.mkIf cfg.enable {
      systemd.tmpfiles.rules = [
        "d ${cfg.stateDir} 0750 forgejo-runner forgejo-runner -"
        "Z ${cfg.stateDir} 0750 forgejo-runner forgejo-runner -"
      ];
      # A refused move stops the start, so the runner never registers again
      # beside its old registration.
      systemd.services.forgejo-actions-runner = {
        requires = [migrationUnit];
        after = [migrationUnit];
      };
    })
  ];
}
