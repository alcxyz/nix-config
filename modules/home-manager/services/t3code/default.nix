# modules/home-manager/services/t3code/default.nix
#
# Runs t3code in headless server mode (t3 serve), listening on all interfaces,
# plus any additional instances. The host firewall controls access to the
# configured ports. T3 and its providers live in a Nix profile that t3-update
# (nix-packages) moves forward without a Home Manager activation (ADR-0077).
{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.services.t3code;
  aiStackProfile = "${config.home.homeDirectory}/.local/state/nix/profiles/ai-stack";
  # The package bundles T3's pinned preview browser with its libraries from the
  # store; each instance links it into its base directory before starting
  # (ADR-0092). Through the profile, the links follow unattended updates.
  previewBrowserBundle = "${aiStackProfile}/libexec/t3code/preview-browser";
  linkPreviewBrowser = pkgs.writeShellApplication {
    name = "t3code-link-preview-browser";
    runtimeInputs = with pkgs; [coreutils];
    # The script sets its own shell options.
    bashOptions = [];
    text = builtins.readFile ./link-preview-browser.sh;
  };
  # Home Manager's session variables reach the systemd user manager only when
  # the graphical login imports them, and T3 can start at boot before that.
  # Each instance therefore reads the profile's file itself at every start, so
  # agent shells get the variables whatever the start order (#689).
  sessionVariablesFile = "${config.home.profileDirectory}/etc/profile.d/hm-session-vars.sh";
  # Agent sessions are the processes T3 starts, so the agent forge account
  # (programs.ai.agentForge, #722) and the agent GitHub App
  # (programs.ai.agentGithub) apply here, after the session
  # variables, and never in login shells, and so does the agent marker that
  # turns on the pre-push hook for fast-forward repositories
  # (programs.ai.prReview); all three come from the private pandora flake.
  # agentSessionVariables follow them. Empty without those modules or when
  # disabled.
  agentSessionCommands =
    (config.programs.ai.agentForge.sessionCommands or "")
    + (config.programs.ai.agentGithub.sessionCommands or "")
    + (config.programs.ai.prReview.sessionCommands or "")
    + concatStrings (mapAttrsToList (name: value: ''
        export ${name}=${escapeShellArg value}
      '')
      cfg.agentSessionVariables);
  sessionEnv = pkgs.writeShellApplication {
    name = "t3code-session-env";
    # The sourced file is written for login shells, not for strict mode.
    bashOptions = [];
    text = ''
      session_vars="''${T3CODE_SESSION_VARS:-${sessionVariablesFile}}"
      if [[ -r "$session_vars" ]]; then
        # An environment imported at login marks the file as sourced; read it
        # anyway so a restart after a deploy gets the current values.
        unset __HM_SESS_VARS_SOURCED
        # shellcheck source=/dev/null
        . "$session_vars"
      else
        echo "No Home Manager session variables at $session_vars; starting without them." >&2
      fi
      ${agentSessionCommands}exec "$@"
    '';
  };
  # Units run the wrapper through a stable link, so a rebuild of the wrapper
  # alone (a nixpkgs update) leaves the command unchanged and restarts nothing.
  sessionEnvLink = "${config.xdg.stateHome}/t3code/bin/t3code-session-env";
  # The primary server keeps the historical unit name and state. Additional
  # instances share its profile, so the updater handles all of them together.
  instances =
    [
      {
        unit = "t3code";
        description = "t3code headless server";
        inherit (cfg) port baseDir;
      }
    ]
    ++ mapAttrsToList (name: instance: {
      unit = "t3code-${name}";
      description = "t3code headless server (${name})";
      inherit (instance) port baseDir;
    })
    cfg.instances;
  # Where the updater reaches a server that listens on cfg.host.
  updaterHost =
    if cfg.host == "0.0.0.0"
    then "127.0.0.1"
    else if cfg.host == "::"
    then "[::1]"
    else if hasInfix ":" cfg.host
    then "[${cfg.host}]"
    else cfg.host;
  updaterConfig = (pkgs.formats.json {}).generate "t3-update.json" {
    user = true;
    flake = cfg.autoUpdate.packageFlakeUri;
    bundle = "ai-stack-upstream";
    profile = aiStackProfile;
    backupDir = "${config.xdg.stateHome}/t3-update";
    inherit (cfg) restartLog;
    inherit (cfg.autoUpdate) settleSeconds;
    instances =
      map (instance: {
        unit = "${instance.unit}.service";
        inherit (instance) baseDir;
        url = "http://${updaterHost}:${toString instance.port}";
      })
      instances;
  };
  # `t3-update run`, `switch PATH` and `idle [UNIT]` for this host's servers.
  updater = pkgs.writeShellScriptBin "t3-update" ''
    exec ${getExe pkgs.t3-update} --config ${updaterConfig} "$@"
  '';
in {
  options.services.t3code = {
    enable = mkEnableOption "t3code headless server";

    aiStackPackage = mkOption {
      type = types.package;
      readOnly = true;
      default = pkgs.ai-stack-upstream;
      defaultText = literalExpression "pkgs.ai-stack-upstream";
      description = "The bundle that seeds the profile, also exposed for consumer validation.";
    };

    port = mkOption {
      type = types.port;
      default = 3773;
      description = "Port to listen on.";
    };

    host = mkOption {
      type = types.str;
      default = "0.0.0.0";
      description = "Interface to bind. Defaults to all interfaces; the NixOS firewall restricts access to Netbird (wt0).";
    };

    baseDir = mkOption {
      type = types.str;
      default = "${config.home.homeDirectory}/.t3";
      description = "Base directory for t3code state (userdata, logs, settings).";
    };

    instances = mkOption {
      type = types.attrsOf (types.submodule ({name, ...}: {
        options = {
          port = mkOption {
            type = types.port;
            description = "Port this instance listens on.";
          };
          baseDir = mkOption {
            type = types.str;
            default = "${config.home.homeDirectory}/.t3-${name}";
            defaultText = literalExpression ''"''${config.home.homeDirectory}/.t3-<name>"'';
            description = "Base directory for this instance's state.";
          };
        };
      }));
      default = {};
      example = literalExpression ''{ work.port = 3774; }'';
      description = ''
        Additional servers, each run as `t3code-<name>.service` with its own
        port and state. They share the primary server's profile and updates;
        an update waits until every instance is idle.
      '';
    };

    agentSessionVariables = mkOption {
      type = types.attrsOf types.str;
      default = {};
      example = literalExpression ''{ EXAMPLE_API_TOKEN_FILE = "/run/user/1000/secrets/agent-token"; }'';
      description = ''
        Environment variables set only in the agent sessions T3 starts, after
        the Home Manager session variables, so an agent identity's credential
        files can replace the operator's for the same variable names. Values
        are literal: they are shell-quoted and never expanded, unlike
        `home.sessionVariables`, so give absolute paths. Login shells keep the
        session variables.
      '';
    };

    agentMemory = {
      max = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "32G";
        description = ''
          Hard memory limit for all agent sessions of all instances together
          (systemd's MemoryMax on `app-t3code.slice`). T3 limits its own
          agent slice below it only to the host's memory less 4 GiB, which
          leaves nothing for a host that does other work too. At the limit the
          kernel kills a process of an agent instead of one anywhere on the
          host. Null leaves T3's limit alone.
        '';
      };

      swapMax = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "4G";
        description = "Swap all agent sessions together may use (MemorySwapMax on the same slice), so that a session at the limit is killed rather than swapping the host to a halt.";
      };
    };

    restartLog = mkOption {
      type = types.str;
      default = "${config.xdg.stateHome}/t3code/managed-restarts.log";
      defaultText = literalExpression ''"''${config.xdg.stateHome}/t3code/managed-restarts.log"'';
      description = "File in which t3-update records every restart (time, tool, units, change) for the t3code-restart-notice session hook.";
    };

    # The host's reboot guard asks the updater per instance; it is a store path
    # only, so the host configuration reads it from here.
    idleCheck = mkOption {
      type = types.raw;
      readOnly = true;
      internal = true;
      default = {
        package = updater;
        instances =
          map (instance: {
            name =
              if instance.unit == "t3code"
              then "primary"
              else removePrefix "t3code-" instance.unit;
            unit = "${instance.unit}.service";
          })
          instances;
      };
      description = "The updater, whose `idle UNIT` checks an instance for live work, and the instances, for the host's reboot guard.";
    };

    autoUpdate = {
      enable = mkEnableOption "the timer for unattended T3 Code and provider updates (ADR-0077), built against the system's nixpkgs from the NixOS flake registry (ADR-0104)";

      packageFlakeUri = mkOption {
        type = types.str;
        example = "git+https://code.example.net/operator/nix-packages.git?ref=promoted";
        description = "nix-packages flake that provides the ai-stack bundles, normally the branch moved by local package promotion (ADR-0080). Each run pins its current revision. The URI must not contain a fragment.";
      };

      calendar = mkOption {
        type = types.str;
        default = "*-*-* 04:00:00";
        description = "systemd OnCalendar expression for unattended updates.";
      };

      randomizedDelaySec = mkOption {
        type = types.str;
        default = "30m";
        description = "Maximum randomized delay applied to the update timer.";
      };

      settleSeconds = mkOption {
        type = types.ints.positive;
        default = 10;
        description = "Seconds every instance must stay without live work before an update restarts them.";
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = !hasInfix "#" cfg.autoUpdate.packageFlakeUri;
        message = "services.t3code.autoUpdate.packageFlakeUri must not contain a fragment.";
      }
      {
        assertion = all (name: builtins.match "[A-Za-z_][A-Za-z0-9_]*" name != null) (attrNames cfg.agentSessionVariables);
        message = "services.t3code.agentSessionVariables names must be shell variable names ([A-Za-z_][A-Za-z0-9_]*).";
      }
      {
        assertion = all (name: builtins.match "[a-z0-9]+(-[a-z0-9]+)*" name != null && name != "auto-update") (attrNames cfg.instances);
        message = "services.t3code.instances names must match [a-z0-9]+(-[a-z0-9]+)* and must not be auto-update.";
      }
      {
        assertion = allUnique (map (instance: instance.port) instances);
        message = "services.t3code instances must use distinct ports.";
      }
      {
        assertion = allUnique (map (instance: instance.baseDir) instances);
        message = "services.t3code instances must use distinct base directories.";
      }
    ];

    systemd.user.services = mkMerge [
      (listToAttrs (map (instance:
          nameValuePair instance.unit {
            Unit = {
              Description = instance.description;
              After = ["network-online.target"];
              Wants = ["network-online.target"];
              # A deploy never restarts T3. A changed unit takes effect at the
              # next update.
              X-RestartIfChanged = false;
            };
            Service = {
              Type = "simple";
              # A missing preview browser must never keep T3 from starting.
              ExecStartPre = "-${linkPreviewBrowser}/bin/t3code-link-preview-browser ${previewBrowserBundle} ${instance.baseDir}";
              ExecStart = "${sessionEnvLink} ${aiStackProfile}/bin/t3 serve --host ${cfg.host} --port ${toString instance.port} --base-dir ${instance.baseDir}";
              Environment = "SHELL=${pkgs.bash}/bin/bash";
              # A clean provider/server exit is still unexpected for a persistent
              # headless environment. Systemd stop operations suppress restarts.
              Restart = "always";
              RestartSec = "10s";
              # t3 serve exits 130 when systemd stops it with SIGTERM; a normal
              # stop or restart must not leave the unit failed.
              SuccessExitStatus = "130";
              StandardOutput = "journal";
              StandardError = "journal";
            };
            Install.WantedBy = ["default.target"];
          })
        instances))
      {
        t3code-auto-update = mkIf cfg.autoUpdate.enable {
          Unit = {
            Description = "Refresh the T3 Code and AI provider profile";
            After = ["network-online.target"];
            Wants = ["network-online.target"];
            # A Home Manager deploy must not kill an update midway through a
            # profile switch or T3 restart.
            X-RestartIfChanged = false;
          };
          Service = {
            Type = "oneshot";
            ExecStart = "${updater}/bin/t3-update run";
            TimeoutStartSec = "3h";
            # Once it has stopped the servers, it finishes even when told to
            # stop. That may take as long as startMinutes, 30 by default.
            KillMode = "mixed";
            TimeoutStopSec = "45min";
            # Busy servers. Any other failure waits for the timer.
            Restart = "on-failure";
            RestartForceExitStatus = "75";
            RestartPreventExitStatus = "1";
            RestartSec = "15m";
          };
        };
      }
    ];

    # A drop-in, not a unit: T3 creates the slice itself, and Home Manager
    # restarts or stops slices it manages, which would end every agent. A
    # drop-in only takes effect at the activation's daemon-reload.
    xdg.configFile."systemd/user/app-t3code.slice.d/50-memory.conf" = mkIf (cfg.agentMemory.max != null || cfg.agentMemory.swapMax != null) {
      text =
        "[Slice]\n"
        + optionalString (cfg.agentMemory.max != null) "MemoryMax=${cfg.agentMemory.max}\n"
        + optionalString (cfg.agentMemory.swapMax != null) "MemorySwapMax=${cfg.agentMemory.swapMax}\n";
    };

    home.sessionPath = ["${aiStackProfile}/bin"];
    home.packages = [updater];
    home.file.${sessionEnvLink}.source = "${sessionEnv}/bin/t3code-session-env";

    # Only a missing profile is seeded. After that the updater owns it, so a
    # deploy never rolls the AI stack back.
    home.activation.t3codeSeedAiStack = lib.hm.dag.entryBetween ["reloadSystemd"] ["writeBoundary"] ''
      if [[ ! -e ${escapeShellArg aiStackProfile} ]]; then
        run ${pkgs.nix}/bin/nix-env --profile ${escapeShellArg aiStackProfile} --set ${cfg.aiStackPackage}
      fi
    '';

    systemd.user.timers.t3code-auto-update = mkIf cfg.autoUpdate.enable {
      Unit.Description = "Scheduled AI stack profile update for T3 Code and its providers";
      Timer = {
        OnCalendar = cfg.autoUpdate.calendar;
        RandomizedDelaySec = cfg.autoUpdate.randomizedDelaySec;
        Persistent = true;
        Unit = "t3code-auto-update.service";
      };
      Install.WantedBy = ["timers.target"];
    };
  };
}
