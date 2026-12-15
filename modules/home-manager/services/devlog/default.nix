# modules/home-manager/services/devlog/default.nix
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.devlog;
  forgejoUsers = lib.concatStringsSep "," ([cfg.forgejo.user] ++ cfg.forgejo.extraUsers);
  forgejoArgs = lib.optionalString (cfg.forgejo.url != null) " -forgejo-url ${cfg.forgejo.url} -forgejo-user ${forgejoUsers}";
  githubArgs = lib.optionalString (cfg.github.app != null) " -github-app ${cfg.github.app}";
  # Creates the dedicated clone on first run; an existing clone is left to devlog's own sync.
  # Both units run this, so the lock makes a concurrent start wait for the first clone.
  ensureClone = pkgs.writeShellScript "devlog-ensure-clone" ''
    set -eu
    repo=${lib.escapeShellArg cfg.repoPath}
    repo=''${repo%/}
    mkdir -p "$(dirname "$repo")"
    exec 9>"$repo.lock"
    ${pkgs.util-linux}/bin/flock 9
    if [ -e "$repo/.git" ]; then
      exit 0
    fi
    if [ -e "$repo" ]; then
      echo "$repo exists but is not a git repository" >&2
      exit 1
    fi
    tmp=$(mktemp -d "$repo.clone.XXXXXX")
    trap 'rm -rf "$tmp"' EXIT
    git clone ${lib.escapeShellArg cfg.repoUrl} "$tmp/repo"
    mv "$tmp/repo" "$repo"
  '';
  execStartPre = lib.optional (cfg.repoUrl != null) "${ensureClone}";
  # A dedicated key replaces the operator's SSH agent, so runs do not depend on
  # an unlocked session and use no broader key than the entries repository
  # needs. -F /dev/null drops the user's ssh config, whose IdentityFile entries
  # would offer personal keys after this one. ssh skips a missing -i file and
  # falls back to its default identities, so the wrapper stops without the key.
  devlogSsh = pkgs.writeShellScript "devlog-ssh" ''
    key=${lib.escapeShellArg (toString cfg.sshKeyFile)}
    if [ ! -r "$key" ]; then
      echo "devlog-ssh: cannot read SSH key $key" >&2
      exit 255
    fi
    exec ${pkgs.openssh}/bin/ssh -F /dev/null -i "$key" -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes "$@"
  '';
  sshEnvironment =
    if cfg.sshKeyFile != null
    then ["GIT_SSH_COMMAND=${devlogSsh}"]
    else ["SSH_AUTH_SOCK=%t/ssh-agent"];
  # Read by devlog itself, so interactive runs can set it the same way.
  providerEnvironment = lib.optional (cfg.preferProvider != null) "DEVLOG_PREFER_PROVIDER=${cfg.preferProvider}";
  sshUnit = lib.optionalAttrs (cfg.sshKeyFile != null) {
    After = ["sops-nix.service"];
    Wants = ["sops-nix.service"];
  };
in {
  options.services.devlog = {
    enable = lib.mkEnableOption "Daily devlog generator";

    schedule = lib.mkOption {
      type = lib.types.str;
      default = "05:00";
      description = "Systemd timer schedule (OnCalendar value). Runs in local timezone after the devlog day closes.";
    };

    repoPath = lib.mkOption {
      type = lib.types.str;
      default = "${config.xdg.stateHome}/devlog";
      defaultText = lib.literalExpression ''"''${config.xdg.stateHome}/devlog"'';
      description = "Git checkout devlog writes entries into. Use a clone nobody edits by hand, since devlog refuses to run on a dirty tree.";
    };

    repoUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "git@forgejo.example.com:user/devlog.git";
      description = "Remote cloned into repoPath when the checkout is missing. Null expects repoPath to exist already.";
    };

    sshKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/home/alc/.ssh/devlog_ed25519";
      description = "Private SSH key, such as a write deploy key limited to the entries repository, used to clone and push repoPath. Null uses the operator's SSH agent.";
    };

    preferProvider = lib.mkOption {
      type = lib.types.nullOr (lib.types.enum ["anthropic" "openai"]);
      default = null;
      example = "anthropic";
      description = "Provider devlog tries first when the shared LLM config's `standard` role has it only as the backup; the primary then becomes the backup. Null keeps the role's order.";
    };

    notifyOnFailure = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Show a desktop notification when a devlog run fails, so failures are not only visible in the journal.";
    };

    forgejo = {
      url = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "https://forgejo.example.com";
        description = "Forgejo base URL read as the primary activity source. Null reads GitHub only.";
      };

      user = lib.mkOption {
        type = lib.types.str;
        default = "alcxyz";
        description = "Forgejo user whose own activity is read.";
      };

      extraUsers = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [];
        example = ["agent-account"];
        description = "Further Forgejo accounts acting for the user, such as agent accounts, whose activity also counts as the user's. The token must be able to read their activity feeds.";
      };

      tokenFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = config.home.sessionVariables.FORGEJO_API_TOKEN_FILE or null;
        defaultText = lib.literalExpression "config.home.sessionVariables.FORGEJO_API_TOKEN_FILE or null";
        description = "File holding a Forgejo API token that can read the user's activity feed and repositories.";
      };
    };

    github.app = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "agent-app";
      description = "GitHub App acting for the user, such as an agent identity, whose pull requests and issues count as the user's. Null counts only the user's own.";
    };

    catchUpDays = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = "Number of recent days the daily timer scans for missing devlog entries.";
    };

    weekly = {
      enable = lib.mkEnableOption "Weekly devlog summary";

      schedule = lib.mkOption {
        type = lib.types.str;
        default = "Mon 06:00";
        description = "Systemd timer OnCalendar value for the weekly summary.";
      };
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      assertions = [
        {
          assertion = cfg.forgejo.url == null || cfg.forgejo.tokenFile != null;
          message = "services.devlog.forgejo.url needs services.devlog.forgejo.tokenFile.";
        }
      ];

      systemd.user.services.devlog = {
        Unit =
          {
            Description = "Generate daily devlog from development activity";
          }
          // sshUnit
          // lib.optionalAttrs cfg.notifyOnFailure {OnFailure = "devlog-failure@%n.service";};
        Service = {
          Type = "oneshot";
          ExecStartPre = execStartPre;
          ExecStart = "${pkgs.devlog}/bin/devlog catch-up -repo ${cfg.repoPath} -days ${toString cfg.catchUpDays}${forgejoArgs}${githubArgs}";
          StandardOutput = "journal";
          StandardError = "journal";
          Environment =
            [
              "PATH=${lib.makeBinPath [pkgs.git pkgs.gh pkgs.claude-code pkgs.codex-cli pkgs.forge-mirror pkgs.coreutils pkgs.bash pkgs.openssh]}"
              "HOME=${config.home.homeDirectory}"
            ]
            ++ sshEnvironment
            ++ providerEnvironment
            ++ lib.optional (cfg.forgejo.url != null) "FORGEJO_API_TOKEN_FILE=${cfg.forgejo.tokenFile}";
        };
      };

      systemd.user.timers.devlog = {
        Unit.Description = "Timer for daily devlog generator";
        Timer = {
          OnCalendar = cfg.schedule;
          Persistent = true;
          Unit = "devlog.service";
        };
        Install.WantedBy = ["timers.target"];
      };
    }

    (lib.mkIf cfg.notifyOnFailure {
      # Instanced by OnFailure with the failed unit's name.
      systemd.user.services."devlog-failure@" = {
        Unit.Description = "Report failed devlog unit %i";
        Service = {
          Type = "oneshot";
          ExecStart = ''${pkgs.libnotify}/bin/notify-send --urgency=critical --app-name=devlog "%i failed" "Inspect it with: journalctl --user -u %i"'';
        };
      };
    })

    (lib.mkIf cfg.weekly.enable {
      systemd.user.services.devlog-weekly = {
        Unit =
          {
            Description = "Generate weekly devlog summary";
          }
          // sshUnit
          // lib.optionalAttrs cfg.notifyOnFailure {OnFailure = "devlog-failure@%n.service";};
        Service = {
          Type = "oneshot";
          ExecStartPre = execStartPre;
          ExecStart = "${pkgs.devlog}/bin/devlog weekly -repo ${cfg.repoPath}";
          StandardOutput = "journal";
          StandardError = "journal";
          Environment =
            [
              "PATH=${lib.makeBinPath [pkgs.git pkgs.claude-code pkgs.codex-cli pkgs.forge-mirror pkgs.coreutils pkgs.openssh]}"
              "HOME=${config.home.homeDirectory}"
            ]
            ++ sshEnvironment
            ++ providerEnvironment;
        };
      };

      systemd.user.timers.devlog-weekly = {
        Unit.Description = "Timer for weekly devlog summary";
        Timer = {
          OnCalendar = cfg.weekly.schedule;
          Persistent = true;
          Unit = "devlog-weekly.service";
        };
        Install.WantedBy = ["timers.target"];
      };
    })
  ]);
}
