# modules/home-manager/services/t3code/default.nix
#
# Runs t3code in headless server mode (t3 serve), listening on all interfaces,
# plus any additional instances. The host firewall controls access to the
# configured ports.
{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.services.t3code;
  managedVersion = getVersion cfg.package;
  # Only the upstream nightly is managed. The channel state file and profile
  # bundle name still record it, so hosts that ran the retired fork channels
  # (fork, fork-nightly, fork-stable) are treated as switching channels.
  managedChannel = "upstream";
  managedVersionState = "${cfg.baseDir}/userdata/managed-t3code-version";
  managedChannelState = "${cfg.baseDir}/userdata/managed-t3code-channel";
  restartMarker = "${cfg.baseDir}/userdata/managed-t3code-restart-required";
  # With unattended updates, T3 and its providers live in a profile the
  # updater replaces without Home Manager activation (ADR-0077).
  profileMode = cfg.autoUpdate.enable;
  aiStackProfile = "${config.home.homeDirectory}/.local/state/nix/profiles/ai-stack";
  seedBundle = cfg.aiStackPackage;
  t3Executable =
    if profileMode
    then "${aiStackProfile}/bin/t3"
    else "${cfg.package}/bin/t3";
  # The package bundles T3's pinned preview browser with its libraries from the
  # store; each instance links it into its base directory before starting
  # (ADR-0092). Through the profile, the links follow unattended updates.
  previewBrowserBundle =
    if profileMode
    then "${aiStackProfile}/libexec/t3code/preview-browser"
    else "${cfg.package}/libexec/t3code/preview-browser";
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
  # instances share its executable, so the guards below cover all of them.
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
  unitNames = map (instance: "${instance.unit}.service") instances;
  # Instance names are restricted to [a-z0-9-], so the list needs no quoting.
  unitArgs = concatStringsSep " " unitNames;
  serviceCgroupPattern = "(^|/)(${concatMapStringsSep "|" escapeRegex unitNames})(/|$)";
  # Every managed restart of a running instance is appended here (time,
  # trigger, restarted units, detail) so an agent whose background work died
  # can learn which unit restarted and when; the t3code-restart-notice hook
  # (programs.ai) reports it on session resume. `t3code-restart-units` lists
  # the running instances before the restart; `t3code-record-restart` writes
  # the record after it, so the time is later than anything the killed
  # process wrote, and even when a unit failed to come back. Recording never
  # blocks the restart: callers treat a failure as a warning.
  restartLog = cfg.restartLog;
  restartUnits = pkgs.writeShellApplication {
    name = "t3code-restart-units";
    runtimeInputs = with pkgs; [systemd];
    text = ''
      for unit in ${unitArgs}; do
        if systemctl --user --quiet is-active "$unit"; then
          echo "$unit"
        fi
      done
    '';
  };
  recordRestart = pkgs.writeShellApplication {
    name = "t3code-record-restart";
    runtimeInputs = with pkgs; [coreutils];
    text = ''
      trigger=$1
      detail=$2
      units=$3
      log="''${T3CODE_RESTART_LOG:-${restartLog}}"
      if [[ -z "$units" ]]; then
        exit 0
      fi
      if mkdir -p "$(dirname "$log")" \
        && printf '%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%S.%6NZ)" "$trigger" "$units" "$detail" >> "$log"; then
        echo "Restarted $units ($trigger: $detail); recorded in $log."
      else
        echo "Restarted $units ($trigger: $detail); could not record it in $log." >&2
      fi
    '';
  };
  # Prints the count of live work summed over every instance's state
  # directory: turns that are preparing, starting, running or waiting, queued
  # turns that are not held, and provider threads that are active or still own
  # background work (background shells, monitors, subagents and tasks). A
  # restart kills that work, so it counts as busy even between turns. Since
  # upstream de34391427 T3 keeps this state in statev2.sqlite and leaves
  # state.sqlite as a frozen copy; older builds still use
  # state.sqlite. The running build writes its database on every event, so
  # per directory the most recently written of the two (database or WAL,
  # nanosecond mtime) is the live one; the other may hold stale rows from a
  # crash and is ignored. When the two were written within an hour of each
  # other, or the older one within the last hour (a tie, a channel switch,
  # or something touching the frozen file), both count, so the guard fails
  # closed during the transition. A write to the frozen file more than an
  # hour after the live one was last written is taken as the live file. The
  # choice is made on every sample, so a database created during the settle
  # window is seen. A missing database counts as idle; one that exists but
  # cannot be read makes the result non-numeric, which callers treat as busy.
  # T3CODE_STATE_DATABASE may name one state directory or one database file.
  # T3CODE_INSTANCE_UNIT narrows the count to one instance's unit, still
  # finding the state directory its running process uses; an unknown unit
  # counts as unreadable.
  activeSessionsFunction = ''
    state_directories=(${escapeShellArgs (map (instance: "${instance.baseDir}/userdata") instances)})
    instance_units=(${unitArgs})
    unknown_instance=""
    if [[ -n "''${T3CODE_INSTANCE_UNIT:-}" ]]; then
      case "$T3CODE_INSTANCE_UNIT" in
        ${concatMapStringsSep "\n    " (instance: "${escapeShellArg "${instance.unit}.service"}) state_directories=(${escapeShellArg "${instance.baseDir}/userdata"}) ;;") instances}
        *)
          state_directories=()
          unknown_instance=1
          ;;
      esac
      instance_units=("$T3CODE_INSTANCE_UNIT")
    fi
    fixed_state_files=()
    if [[ -d "''${T3CODE_STATE_DATABASE:-}" ]]; then
      state_directories=("$T3CODE_STATE_DATABASE")
    elif [[ -n "''${T3CODE_STATE_DATABASE:-}" ]]; then
      state_directories=()
      fixed_state_files=("$T3CODE_STATE_DATABASE")
    else
      # A running instance keeps the state directory it was started with
      # until it restarts, even when the configuration names another one.
      # Read it from the process itself: after a systemd reload the unit's
      # ExecStart already shows the new configuration.
      for unit in "''${instance_units[@]}"; do
        main_pid=$(systemctl --user show "$unit" --property=MainPID --value 2>/dev/null) || main_pid=""
        if [[ ! "$main_pid" =~ ^[1-9][0-9]*$ ]]; then
          continue
        fi
        running_base_dir=$(tr '\0' '\n' 2>/dev/null < "''${T3CODE_PROC_ROOT:-/proc}/$main_pid/cmdline" \
          | sed -n '/^--base-dir$/{n;p;q}') || running_base_dir=""
        if [[ -n "$running_base_dir" && " ''${state_directories[*]} " != *" $running_base_dir/userdata "* ]]; then
          state_directories+=("$running_base_dir/userdata")
        fi
      done
    fi
    # Latest write to the database or its WAL, in nanoseconds; 0 if absent.
    # A read-only open (this guard's own) creates an empty WAL with a fresh
    # mtime, so an empty WAL is not a write.
    written_at() {
      local newest=0 time file
      for file in "$1" "$1-wal"; do
        if [[ -e "$file" ]] && [[ "$file" == "$1" || -s "$file" ]]; then
          time=$(stat -c %.9Y "$file" 2>/dev/null | tr -d .) || time=0
          [[ "$time" =~ ^[0-9]+$ ]] || time=0
          ((time > newest)) && newest=$time
        fi
      done
      echo "$newest"
    }
    ambiguity_window=$((3600 * 1000000000))
    live_state_files() {
      local directory v2_time legacy_time older now
      now=$(date +%s%N)
      printf '%s\n' "''${fixed_state_files[@]}"
      for directory in "''${state_directories[@]}"; do
        v2_time=$(written_at "$directory/statev2.sqlite")
        legacy_time=$(written_at "$directory/state.sqlite")
        older=$((v2_time < legacy_time ? v2_time : legacy_time))
        newer=$((v2_time < legacy_time ? legacy_time : v2_time))
        if ((v2_time == 0 && legacy_time == 0)); then
          continue
        elif ((older > 0 && (newer - older < ambiguity_window || now - older < ambiguity_window))); then
          printf '%s\n' "$directory/statev2.sqlite" "$directory/state.sqlite"
        elif ((v2_time > legacy_time)); then
          echo "$directory/statev2.sqlite"
        else
          echo "$directory/state.sqlite"
        fi
      done
    }
    t3_sql() {
      sqlite3 -readonly -cmd '.timeout 5000' "$1" "$2"
    }
    live_work() {
      local database=$1 has_v2
      has_v2=$(t3_sql "$database" "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'orchestration_v2_projection_runs';") || return 1
      if [[ "$has_v2" == 1 ]]; then
        t3_sql "$database" "SELECT
          (SELECT count(*) FROM orchestration_v2_projection_runs
            WHERE status IN ('preparing', 'starting', 'running', 'waiting')
              OR (status = 'queued'
                AND (NOT json_valid(payload_json) OR json_extract(payload_json, '$.queueHeld') IS NOT 1)))
          + (SELECT count(*) FROM orchestration_v2_projection_provider_threads
            WHERE status = 'active'
              OR (json_valid(payload_json) AND json_array_length(payload_json, '$.pendingBackgroundTasks') > 0));"
      else
        t3_sql "$database" "SELECT count(*) FROM projection_thread_sessions WHERE status IN ('starting', 'running');"
      fi
    }
    active_sessions() {
      local total=0 database count
      if [[ -n "$unknown_instance" ]]; then
        echo unreadable
        return
      fi
      while IFS= read -r database; do
        if [[ -z "$database" || ! -e "$database" ]]; then
          continue
        fi
        count=$(live_work "$database") || count=""
        if [[ ! "$count" =~ ^[0-9]+$ ]]; then
          echo unreadable
          return
        fi
        total=$((total + count))
      done < <(live_state_files)
      echo "$total"
    }
  '';
  # Lists the running instances whose loaded command line differs from the
  # unit Home Manager has just linked, a change only a restart applies: a new
  # executable, the session environment wrapper or another argument. Runs
  # before the systemd reload, so the loaded command is still the old one.
  # Prints "unknown" for a running instance whose commands cannot be read.
  changedUnitsFunction = ''
    managed_units="''${T3CODE_MANAGED_UNITS:-${config.xdg.configHome}/systemd/user}"
    loaded_command() {
      systemctl --user show "$1" --property=ExecStart --value \
        | sed -nE 's/^\{ path=[^;]* ; argv\[\]=([^;]*[^; ]) *;.*/\1/p'
    }
    changed_units() {
      local unit loaded managed
      for unit in ${unitArgs}; do
        if ! systemctl --user --quiet is-active "$unit"; then
          continue
        fi
        # An instance that is no longer configured is left to Home Manager.
        if [[ ! -r "$managed_units/$unit" ]]; then
          continue
        fi
        loaded=$(loaded_command "$unit")
        managed=$(sed -nE 's/^ExecStart=(.*[^ ]) *$/\1/p' "$managed_units/$unit" | head -n1)
        if [[ -z "$loaded" || -z "$managed" ]]; then
          echo unknown
        elif [[ "$loaded" != "$managed" ]]; then
          echo "$unit"
        fi
      done
    }
  '';
  activationGuard = pkgs.writeShellApplication {
    name = "t3code-activation-guard";
    runtimeInputs = with pkgs; [
      coreutils
      gnugrep
      gnused
      sqlite
      systemd
    ];
    text = ''
      managed_version=${escapeShellArg managedVersion}
      managed_channel=${escapeShellArg managedChannel}
      channel_state="''${T3CODE_CHANNEL_STATE:-${managedChannelState}}"
      version_state="''${T3CODE_VERSION_STATE:-${managedVersionState}}"
      restart_marker="''${T3CODE_RESTART_MARKER:-${restartMarker}}"
      cgroup_file="''${T3CODE_CGROUP_FILE:-/proc/self/cgroup}"
      # A marker left by an earlier activation whose restart was deferred or
      # failed stays pending: after the unit reload the loaded ExecStart
      # already matches the managed one, so only the marker remembers that
      # the old process is still running. The apply step re-checks idle.

      version_is_older() {
        local candidate=$1
        local accepted=$2
        [[ "$candidate" != "$accepted" ]] \
          && [[ "$(printf '%s\n%s\n' "$candidate" "$accepted" | sort -V | head -n1)" == "$candidate" ]]
      }

      accepted_version=""
      if [[ -r "$version_state" ]]; then
        read -r accepted_version < "$version_state" || true
        if [[ ! "$accepted_version" =~ ^[0-9][0-9A-Za-z._+-]*$ ]]; then
          echo "Ignoring invalid managed T3 Code version state at $version_state." >&2
          accepted_version=""
        fi
      fi

      ${changedUnitsFunction}

      # Every running instance shares the managed executable, so each one's
      # loaded version counts towards the downgrade check and the restart.
      # The executable follows the session environment wrapper, if any.
      running=false
      for unit in ${unitArgs}; do
        if ! systemctl --user --quiet is-active "$unit"; then
          continue
        fi
        running=true
        loaded_version=$(loaded_command "$unit" \
          | sed -nE 's#^(.* )?/nix/store/[a-z0-9]+-t3code-([^/ ]+)/bin/t3( .*)?$#\2#p')
        if [[ -n "$loaded_version" ]] \
          && { [[ -z "$accepted_version" ]] || version_is_older "$accepted_version" "$loaded_version"; }; then
          accepted_version=$loaded_version
        fi
      done

      accepted_channel=upstream
      if [[ -r "$channel_state" ]]; then
        read -r accepted_channel < "$channel_state" || true
      fi
      # The retired fork channels remain valid state: moving off one is a
      # channel change, not a downgrade.
      if [[ "$accepted_channel" != upstream && "$accepted_channel" != fork && "$accepted_channel" != fork-nightly && "$accepted_channel" != fork-stable ]]; then
        echo "Invalid managed T3 Code channel state at $channel_state." >&2
        exit 76
      fi

      # Selecting another channel is an intentional package change. Versions
      # from independent release lines cannot be ordered as ordinary updates.
      if [[ "$accepted_channel" == "$managed_channel" && -n "$accepted_version" ]] && version_is_older "$managed_version" "$accepted_version"; then
        if [[ "''${T3CODE_ALLOW_DOWNGRADE:-0}" != "1" ]]; then
          echo "Refusing to downgrade managed T3 Code from $accepted_version to $managed_version." >&2
          echo "Promote the newer nix-packages revision into flake.lock, or set T3CODE_ALLOW_DOWNGRADE=1 for an intentional rollback." >&2
          exit 76
        fi
        echo "T3 Code downgrade from $accepted_version to $managed_version explicitly allowed." >&2
      fi

      if [[ "$running" != true ]]; then
        exit 0
      fi

      changed=$(changed_units)
      if grep -qx unknown <<<"$changed"; then
        echo "Unable to compare the loaded and managed T3 Code commands; refusing a potentially disruptive restart." >&2
        exit 75
      fi
      if [[ -z "$changed" ]]; then
        exit 0
      fi

      if grep -qE ${escapeShellArg serviceCgroupPattern} "$cgroup_file"; then
        echo "Refusing to restart T3 Code from a process running inside a T3 Code service." >&2
        echo "Run the activation through t3code-auto-update.service so it can finish independently." >&2
        exit 75
      fi

      # An empty marker means every running instance; a list left by an
      # earlier deferred restart is superseded by this executable change.
      allow_managed_restart() {
        mkdir -p "$(dirname "$restart_marker")"
        : > "$restart_marker"
      }

      if [[ "''${T3CODE_ALLOW_ACTIVE_RESTART:-0}" == "1" ]]; then
        echo "T3 Code active-session restart guard explicitly bypassed."
        allow_managed_restart
        exit 0
      fi

      ${activeSessionsFunction}
      first_count=$(active_sessions)
      if [[ ! "$first_count" =~ ^[0-9]+$ ]]; then
        echo "Unable to read T3 Code session state; refusing a potentially disruptive restart." >&2
        exit 75
      fi

      if ((first_count > 0)); then
        echo "T3 Code has $first_count active turn(s) or background task(s); deferring the Home Manager activation." >&2
        echo "Retry when they finish, or set T3CODE_ALLOW_ACTIVE_RESTART=1 for an intentional interruption." >&2
        exit 75
      fi

      sleep ${toString cfg.restartGuard.settleSeconds}
      second_count=$(active_sessions)
      if [[ ! "$second_count" =~ ^[0-9]+$ || "$second_count" != "0" ]]; then
        echo "T3 Code became active during the restart guard window; deferring activation." >&2
        exit 75
      fi

      echo "T3 Code is idle; allowing the managed executable to change."
      allow_managed_restart
    '';
  };

  # With the AI stack profile the executable path never changes, so only a
  # Home Manager change to the command line (such as adding the session
  # environment wrapper) needs a restart. Unlike the guard above this never
  # blocks the activation: it writes the marker, and t3codeApplyManagedUnit
  # restarts T3 once it is idle or keeps the marker for a later activation.
  unitChangeCheck = pkgs.writeShellApplication {
    name = "t3code-unit-change-check";
    runtimeInputs = with pkgs; [
      coreutils
      gnugrep
      gnused
      systemd
    ];
    text = ''
      restart_marker="''${T3CODE_RESTART_MARKER:-${restartMarker}}"
      ${changedUnitsFunction}
      changed=$(changed_units)
      if grep -qx unknown <<<"$changed"; then
        echo "Unable to compare the loaded and managed T3 Code commands of a running instance." >&2
      fi
      changed=$(grep -vx unknown <<<"$changed" | tr '\n' ' ' || true)
      if [[ -n "''${changed% }" ]]; then
        # Instances share the command shape; an empty marker restarts every
        # running one, as after an executable change.
        mkdir -p "$(dirname "$restart_marker")"
        : > "$restart_marker"
        echo "T3 Code command changed for ''${changed% }; restarting the running instances once T3 Code is idle."
      fi
    '';
  };

  # Exits 0 once T3 has had no live turns or background work for the settle
  # window, 75 (retry later) otherwise.
  idleCheck = pkgs.writeShellApplication {
    name = "t3code-idle-check";
    runtimeInputs = with pkgs; [coreutils gnused sqlite systemd];
    text = ''
      if [[ "''${T3CODE_ALLOW_ACTIVE_RESTART:-0}" == "1" ]]; then
        echo "T3 Code active-session guard explicitly bypassed."
        exit 0
      fi
      ${activeSessionsFunction}
      count=$(active_sessions)
      if [[ "$count" == 0 ]]; then
        sleep "''${T3CODE_SETTLE_SECONDS:-${toString cfg.restartGuard.settleSeconds}}"
        count=$(active_sessions)
      fi
      if [[ "$count" != 0 ]]; then
        echo "T3 Code has live turns or background work, or its state is unreadable ($count); deferring the restart." >&2
        echo "Retry when they finish, or set T3CODE_ALLOW_ACTIVE_RESTART=1 for an intentional interruption." >&2
        exit 75
      fi
    '';
  };

  # ADR-0077: switch the AI stack profile to a built bundle, refusing
  # same-channel downgrades and restarting T3 only when it is idle.
  aiStackSwitch = pkgs.writeShellApplication {
    name = "t3code-ai-stack-switch";
    runtimeInputs = with pkgs; [
      coreutils
      gnused
      nix
      systemd
    ];
    text = ''
      candidate=$1
      profile="''${T3CODE_AI_STACK_PROFILE:-${aiStackProfile}}"
      channel=${escapeShellArg managedChannel}
      current=""
      if [[ -e "$profile" ]]; then
        current=$(readlink -f "$profile")
      fi
      if [[ "$candidate" == "$current" ]]; then
        echo "The AI stack profile is already current."
        exit 0
      fi

      t3_version() {
        { readlink "$1/bin/t3" || true; } | sed -nE 's#^/nix/store/[a-z0-9]+-t3code-([^/]+)/bin/t3$#\1#p'
      }
      current_channel=$(sed -nE 's#^/nix/store/[a-z0-9]+-ai-stack-(.+)$#\1#p' <<<"$current")
      new_version=$(t3_version "$candidate")
      old_version=""
      if [[ -n "$current" ]]; then
        old_version=$(t3_version "$current")
      fi
      if [[ -z "$new_version" ]]; then
        echo "Cannot read the T3 Code version of $candidate." >&2
        exit 76
      fi
      if [[ "$current_channel" == "$channel" && -n "$old_version" && "$new_version" != "$old_version" ]] \
        && [[ "$(printf '%s\n%s\n' "$new_version" "$old_version" | sort -V | head -n1)" == "$new_version" ]] \
        && [[ "''${T3CODE_ALLOW_DOWNGRADE:-0}" != "1" ]]; then
        echo "Refusing to downgrade T3 Code from $old_version to $new_version." >&2
        echo "Set T3CODE_ALLOW_DOWNGRADE=1 for an intentional rollback." >&2
        exit 76
      fi

      summary="$candidate (T3 ''${old_version:-none} -> $new_version)"
      if [[ "''${T3CODE_AUTO_UPDATE_DRY_RUN:-0}" == "1" ]]; then
        echo "Dry run complete; would switch the AI stack to $summary."
        exit 0
      fi

      t3_active=false
      if systemctl --user --quiet is-active ${unitArgs}; then
        t3_active=true
        ${idleCheck}/bin/t3code-idle-check
      fi
      nix-env --profile "$profile" --set "$candidate"
      echo "Switched the AI stack to $summary."
      if [[ "$t3_active" == true ]]; then
        # Instances share the profile; restart the running ones together.
        running=$(${restartUnits}/bin/t3code-restart-units | tr '\n' ' ')
        restart_status=0
        systemctl --user try-restart ${unitArgs} || restart_status=$?
        ${recordRestart}/bin/t3code-record-restart t3code-ai-stack-switch "T3 ''${old_version:-none} -> $new_version" "''${running% }" \
          || echo "Could not record the restart." >&2
        exit "$restart_status"
      fi
    '';
  };

  autoUpdate = pkgs.writeShellApplication {
    name = "t3code-auto-update";
    runtimeInputs = with pkgs; [
      git
      jq
      nix
      openssh
    ];
    text = ''
      channel=${escapeShellArg managedChannel}
      package_flake_default=${escapeShellArg cfg.autoUpdate.packageFlakeUri}
      # Build against the running system's nixpkgs (ADR-0104): the desktop app
      # loads the system's graphics driver, which needs the system's glibc.
      # NixOS points the system registry's nixpkgs at the source it was built
      # from.
      registry=''${T3CODE_SYSTEM_REGISTRY:-/etc/nix/registry.json}
      if ! system_nixpkgs=$(jq -er '[.flakes[]? | select(.from.id == "nixpkgs" and .to.type == "path") | .to.path] | first // empty' "$registry"); then
        echo "No nixpkgs path in $registry, so the AI stack cannot be built against the system's nixpkgs." >&2
        exit 76
      fi
      # Pin the moving ref once, so the build and the log name one revision.
      package_flake=$(nix flake metadata --refresh --json "''${T3CODE_PACKAGE_FLAKE:-$package_flake_default}" | jq -er .url)
      echo "Building ai-stack-$channel from $package_flake with the system's nixpkgs $system_nixpkgs"
      candidate=$(nix build --no-link --print-out-paths "$package_flake#ai-stack-$channel" \
        --override-input nixpkgs "path:$system_nixpkgs" \
        --override-input nixpkgs-unstable "path:$system_nixpkgs")
      exec ${aiStackSwitch}/bin/t3code-ai-stack-switch "$candidate"
    '';
  };
in {
  options.services.t3code = {
    enable = mkEnableOption "t3code headless server";

    package = mkOption {
      type = types.package;
      default = pkgs.t3code;
      defaultText = literalExpression "pkgs.t3code";
      description = "T3 Code package to run and protect from unintended downgrades.";
    };

    aiStackPackage = mkOption {
      type = types.package;
      readOnly = true;
      default = pkgs."ai-stack-${managedChannel}";
      defaultText = literalExpression ''pkgs."ai-stack-upstream"'';
      description = "The aggregate used to seed the managed AI stack profile, also exposed for consumer validation.";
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
        port and state. They share the primary server's package, AI stack
        profile, update timer and restart guards; a restart waits until every
        instance is idle.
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

    restartLog = mkOption {
      type = types.str;
      default = "${config.xdg.stateHome}/t3code/managed-restarts.log";
      defaultText = literalExpression ''"''${config.xdg.stateHome}/t3code/managed-restarts.log"'';
      description = "File that records every managed restart of a running T3 Code instance (time, trigger, units, detail) for the t3code-restart-notice session hook.";
    };

    restartGuard = {
      enable = mkEnableOption "deferring T3 Code package restarts while turns or background work are active" // {default = true;};

      settleSeconds = mkOption {
        type = types.ints.positive;
        default = 10;
        description = "Seconds T3 Code must remain without live turns or background work before a managed restart may proceed.";
      };
    };

    # The host's reboot guard asks the same check per instance; it is a
    # store path only, so the host configuration reads it from here.
    idleCheck = mkOption {
      type = types.raw;
      readOnly = true;
      internal = true;
      default = {
        package = idleCheck;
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
      description = "The idle check and the instances it can check, for the host's reboot guard.";
    };

    autoUpdate = {
      enable = mkEnableOption "unattended T3 Code and provider updates through the ai-stack profile (ADR-0077), built against the system's nixpkgs from the NixOS flake registry (ADR-0104)";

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
    };
  };

  config = mkIf cfg.enable {
    assertions =
      optional cfg.autoUpdate.enable {
        assertion = !hasInfix "#" cfg.autoUpdate.packageFlakeUri;
        message = "services.t3code.autoUpdate.packageFlakeUri must not contain a fragment.";
      }
      ++ [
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
              # Home Manager's service switch must never restart T3 implicitly. The
              # activation guard records an approved executable change and the
              # post-reload activation step applies that restart explicitly.
              X-RestartIfChanged = !cfg.restartGuard.enable;
            };
            Service = {
              Type = "simple";
              # A missing preview browser must never keep T3 from starting.
              ExecStartPre = "-${linkPreviewBrowser}/bin/t3code-link-preview-browser ${previewBrowserBundle} ${instance.baseDir}";
              ExecStart = "${sessionEnvLink} ${t3Executable} serve --host ${cfg.host} --port ${toString instance.port} --base-dir ${instance.baseDir}";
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
            ExecStart = "${autoUpdate}/bin/t3code-auto-update";
            TimeoutStartSec = "3h";
            Restart = "on-failure";
            RestartForceExitStatus = "75";
            RestartPreventExitStatus = "76";
            RestartSec = "15m";
          };
        };
      }
    ];

    home.sessionPath = mkIf profileMode ["${aiStackProfile}/bin"];
    home.packages = mkIf profileMode [aiStackSwitch];
    home.file.${sessionEnvLink}.source = "${sessionEnv}/bin/t3code-session-env";

    # Seed the profile on first deployment or a channel change. After that
    # the updater owns it, so a deploy never rolls the AI stack back.
    home.activation.t3codeSeedAiStack = mkIf profileMode (
      lib.hm.dag.entryBetween ["reloadSystemd"] ["writeBoundary"] ''
        profile=${escapeShellArg aiStackProfile}
        current=""
        if [[ -e "$profile" ]]; then
          current=$(readlink -f "$profile")
        fi
        current_channel=$(${pkgs.gnused}/bin/sed -nE 's#^/nix/store/[a-z0-9]+-ai-stack-(.+)$#\1#p' <<<"$current")
        if [[ -z "$current" || "$current_channel" != ${escapeShellArg managedChannel} ]]; then
          run ${pkgs.nix}/bin/nix-env --profile "$profile" --set ${seedBundle}
          if ${pkgs.systemd}/bin/systemctl --user --quiet is-active ${unitArgs}; then
            if ${idleCheck}/bin/t3code-idle-check; then
              run mkdir -p "$(dirname ${escapeShellArg restartMarker})"
              run ${pkgs.coreutils}/bin/truncate -s 0 ${escapeShellArg restartMarker}
            else
              warnEcho "T3 Code is busy; restart the running T3 Code services (${unitArgs}) later to use the seeded AI stack."
            fi
          fi
        fi
      ''
    );

    home.activation.t3codeRestartGuard = mkIf (cfg.restartGuard.enable && !profileMode) (
      lib.hm.dag.entryBetween ["reloadSystemd"] ["linkGeneration"] ''
        run ${activationGuard}/bin/t3code-activation-guard
      ''
    );

    home.activation.t3codeScheduleUnitRestart = mkIf (cfg.restartGuard.enable && profileMode) (
      lib.hm.dag.entryBetween ["reloadSystemd"] ["linkGeneration"] ''
        run ${unitChangeCheck}/bin/t3code-unit-change-check \
          || warnEcho "Could not check the T3 Code units for changes; restart them later if their command changed."
      ''
    );

    home.activation.t3codeApplyManagedUnit = mkIf cfg.restartGuard.enable (
      lib.hm.dag.entryAfter ["reloadSystemd"] ''
        restart_marker=${escapeShellArg restartMarker}
        if [[ -e "$restart_marker" ]]; then
          # The marker names the units still to restart (empty: every running
          # one). A unit that started after the marker was written has been
          # restarted some other way, and a unit someone stopped after that
          # stays stopped; both are dropped. A unit that failed earlier (also
          # after reset-failed) is kept. Nothing left means the restart
          # already happened.
          marker_time=$(${pkgs.coreutils}/bin/stat -c %Y "$restart_marker")
          pending=$(<"$restart_marker")
          if [[ -z "$pending" ]]; then
            pending=$(${restartUnits}/bin/t3code-restart-units | tr '\n' ' ')
          fi
          needed=""
          for unit in $pending; do
            # An instance removed or renamed since the marker was written.
            case " ${unitArgs} " in
              *" $unit "*) ;;
              *) continue ;;
            esac
            state=$(${pkgs.systemd}/bin/systemctl --user show "$unit" --property=ActiveState --value)
            entered=$(${pkgs.systemd}/bin/systemctl --user show --timestamp=unix "$unit" --property=ActiveEnterTimestamp --value)
            stopped=$(${pkgs.systemd}/bin/systemctl --user show --timestamp=unix "$unit" --property=InactiveEnterTimestamp --value)
            entered="''${entered#@}"
            stopped="''${stopped#@}"
            [[ "$entered" =~ ^[0-9]+$ ]] || entered=0
            [[ "$stopped" =~ ^[0-9]+$ ]] || stopped=0
            # Whole seconds: a stop in the marker's own second counts as
            # later, so a failed restart waits a second before rewriting it.
            if { [[ "$state" == active ]] && ((entered > marker_time)); } \
              || { [[ "$state" == inactive ]] && ((stopped >= marker_time)); }; then
              continue
            fi
            needed="$needed$unit "
          done
          needed="''${needed% }"
          cgroup_file="''${T3CODE_CGROUP_FILE:-/proc/self/cgroup}"
          if [[ -z "$needed" ]]; then
            run rm -f "$restart_marker"
          elif grep -qE ${escapeShellArg serviceCgroupPattern} "$cgroup_file"; then
            # Restarting from inside T3 would kill this activation; keep the
            # marker for one run from outside and finish the activation.
            warnEcho "Not restarting T3 Code from inside its own service cgroup; the restart marker is kept."
          elif ! ${idleCheck}/bin/t3code-idle-check; then
            # A marker kept by an earlier deferred or failed restart must not
            # interrupt live work on a later activation. Like `run`, a dry
            # run leaves the marker alone.
            if [[ -v DRY_RUN ]]; then
              echo "printf '%s\n' \"$needed\" > $restart_marker"
            else
              printf '%s\n' "$needed" > "$restart_marker"
            fi
            warnEcho "T3 Code is busy; the restart marker is kept for a later activation."
          else
            # Instances share the executable; restart them together. `restart`
            # also brings back a unit that an earlier attempt left stopped.
            restart_status=0
            # shellcheck disable=SC2086
            run ${pkgs.systemd}/bin/systemctl --user restart $needed || restart_status=$?
            run ${recordRestart}/bin/t3code-record-restart home-manager-activation "managed command or AI stack changed" "$needed" \
              || warnEcho "Could not record the restart."
            # A failed restart keeps the marker, naming only the units that
            # did not come back, and fails the activation, as an aborted
            # restart always did; the next activation retries those.
            if ((restart_status != 0)); then
              remaining=""
              for unit in $needed; do
                ${pkgs.systemd}/bin/systemctl --user --quiet is-active "$unit" || remaining="$remaining$unit "
              done
              sleep 1
              printf '%s\n' "''${remaining:-$needed}" > "$restart_marker"
              errorEcho "Restarting T3 Code failed (exit $restart_status); the restart marker is kept."
              exit "$restart_status"
            fi
            run rm -f "$restart_marker"
          fi
        fi
      ''
    );

    home.activation.t3codeRecordManagedVersion = mkIf (!profileMode) (
      lib.hm.dag.entryAfter (
        ["reloadSystemd"] ++ optional cfg.restartGuard.enable "t3codeApplyManagedUnit"
      ) ''
        version_state=${escapeShellArg managedVersionState}
        run mkdir -p "$(dirname "$version_state")"
        tmp=$(mktemp "''${version_state}.XXXXXX")
        printf '%s\n' ${escapeShellArg managedVersion} > "$tmp"
        chmod 0644 "$tmp"
        run mv -f "$tmp" "$version_state"
        channel_state=${escapeShellArg managedChannelState}
        channel_tmp=$(mktemp "''${channel_state}.XXXXXX")
        printf '%s\n' ${escapeShellArg managedChannel} > "$channel_tmp"
        chmod 0644 "$channel_tmp"
        run mv -f "$channel_tmp" "$channel_state"
      ''
    );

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
