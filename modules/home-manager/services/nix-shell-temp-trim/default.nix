# modules/home-manager/services/nix-shell-temp-trim/default.nix
#
# Daily emptying of the /tmp/nix-shell.* directories that `nix develop` creates
# as TMPDIR and leaves behind. Node and TypeScript fill them with compile
# caches, one set per shell. The 10-day cleanup of systemd-tmpfiles counts the
# access time of directories too, so any scan of /tmp keeps them longer.
#
# This goes by modification time only. A directory is emptied when neither it
# nor anything in it changed for maxAgeDays and no process of the user has a
# file, a listening socket or its working directory in it. The empty directory
# stays, because a program that still runs may have it as TMPDIR, and is removed
# after emptyMaxAgeDays more. This job reads the directories itself, so it cannot
# leave that to systemd-tmpfiles.
#
# `nix develop` also leaves an empty /tmp/nix-develop-PID-N behind, which held
# only its start script. Those go after maxAgeDays.
#
# With claudeSessionMaxAgeDays it also removes what Claude Code keeps for a
# session in /tmp/claude-UID/PROJECT/SESSION, by the same rules, once the
# session's transcript has not changed for as long either. Linux only.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.nix-shell-temp-trim;

  trim = pkgs.writeShellApplication {
    name = "nix-shell-temp-trim";
    runtimeInputs = [pkgs.coreutils pkgs.findutils pkgs.gnused];
    text = ''
      # Always /tmp, so that no argument can point the deletions elsewhere.
      [ "$#" -eq 0 ] || { echo "nix-shell-temp-trim takes no arguments" >&2; exit 2; }
      root=/tmp
      # The paths of processes and mounts have no symlinks in them. find follows
      # none below the root, so its paths are the same unless the root is one.
      [ ! -L "$root" ] || { echo "$root is a symlink, so nothing is removed" >&2; exit 1; }
      claude_root="$root/claude-$(id -u)"
      max_age_minutes=$(( ${toString cfg.maxAgeDays} * 1440 ))
      empty_max_age_minutes=$(( ${toString cfg.emptyMaxAgeDays} * 1440 ))
      emptied=0
      removed=0
      leftovers=0
      kept=0
      status=0

      # delete <directory> [test]: a copy of a Nix package has read-only
      # directories, and nothing in them can go until they are writable. That
      # includes the directory itself, also where the test keeps it.
      delete() {
        find "$1" -xdev -type d -user "$(id -u)" ! -perm -u+w -exec chmod u+w {} + \
          && find "$1" -xdev "''${@:2}" -delete
      }

      # Directories in which a process has a file open, works or has bound a
      # socket. Processes that end meanwhile, and those of other users, cannot be
      # read. A socket shows its path only in /proc/net/unix.
      declare -A in_use=()
      while IFS= read -r path; do
        rest=''${path#"$root"/}
        case "$path" in
          "$root"/nix-shell.* | "$root"/nix-develop-*) in_use["$root/''${rest%%/*}"]=1 ;;
          "$claude_root"/*/*)
            rest=''${path#"$claude_root"/}
            project=''${rest%%/*}
            session=''${rest#*/}
            in_use["$claude_root/$project/''${session%%/*}"]=1
            ;;
        esac
      done < <(
        find /proc/[0-9]*/fd /proc/[0-9]*/cwd -maxdepth 1 -type l \
          \( -lname "$root/nix-shell.*" -o -lname "$root/nix-develop-*" -o -lname "$claude_root/*" \) \
          -printf '%l\n' 2>/dev/null || true
        sed -n 's|^[^/]*/|/|p' /proc/net/unix
      )

      # Mount points below the root. Paths are compared as mountinfo writes them,
      # since a decoded one is ambiguous to read line by line.
      escape() {
        local path=$1
        path=''${path//\\/'\134'}
        path=''${path// /'\040'}
        path=''${path//$'\t'/'\011'}
        printf '%s' "''${path//$'\n'/'\012'}"
      }
      mounts=()
      while read -r _ _ _ _ mount _; do
        [[ "$mount" != "$root"/* ]] || mounts+=("$mount")
      done < /proc/self/mountinfo

      # busy <directory>: a process uses it, or a mount is at, in or above it.
      # find -xdev enters a mount that it starts at, and any bind mount of the
      # same filesystem.
      busy() {
        local path mount
        [ -z "''${in_use["$1"]:-}" ] || return 0
        [ "''${#mounts[@]}" -gt 0 ] || return 1
        path=$(escape "$1")
        for mount in "''${mounts[@]}"; do
          [[ "$mount/" != "$path"/* && "$path/" != "$mount"/* ]] || return 0
        done
        return 1
      }

      while IFS= read -r -d "" dir; do
        if busy "$dir"; then
          kept=$(( kept + 1 ))
          continue
        fi
        # An unreadable directory counts as recent.
        if ! recent=$(find "$dir" -xdev -mindepth 1 -mmin "-$max_age_minutes" -print -quit) \
          || [ -n "$recent" ]; then
          kept=$(( kept + 1 ))
          continue
        fi
        if delete "$dir" -mindepth 1; then
          emptied=$(( emptied + 1 ))
        else
          echo "could not empty $dir" >&2
          status=1
        fi
      done < <(
        find "$root" -xdev -mindepth 1 -maxdepth 1 -type d -name 'nix-shell.*' \
          -user "$(id -u)" -mmin "+$max_age_minutes" ! -empty -print0
      )

      # Emptying a directory changes it, so its age starts again there.
      while IFS= read -r -d "" dir; do
        ! busy "$dir" || continue
        if rmdir -- "$dir"; then
          removed=$(( removed + 1 ))
        else
          status=1
        fi
      done < <(
        find "$root" -xdev -mindepth 1 -maxdepth 1 -type d -name 'nix-shell.*' \
          -user "$(id -u)" -mmin "+$empty_max_age_minutes" -empty -print0
      )

      while IFS= read -r -d "" dir; do
        ! busy "$dir" || continue
        if rmdir -- "$dir"; then
          leftovers=$(( leftovers + 1 ))
        else
          status=1
        fi
      done < <(
        find "$root" -xdev -mindepth 1 -maxdepth 1 -type d \
          -regextype posix-extended -regex '.*/nix-develop-[0-9]+-[0-9]+' \
          -user "$(id -u)" -mmin "+$max_age_minutes" -empty -print0
      )
      ${lib.optionalString (cfg.claudeSessionMaxAgeDays != null) ''
        session_max_age_minutes=$(( ${toString cfg.claudeSessionMaxAgeDays} * 1440 ))
        sessions=0
        # Sessions with a recent transcript, also those of a session's agents.
        # Seeing none proves nothing, so no session is removed unless there are
        # transcripts and all projects can be read, also behind symlinks. With
        # -L, find gives the type l only to a symlink whose target is missing.
        projects="$HOME/.claude/projects"
        declare -A active=()
        transcripts=$(mktemp)
        trap 'rm -f "$transcripts"' EXIT
        if [ -n "$(find -L "$projects" -mindepth 2 -name '*.jsonl' -print -quit)" ] \
          && [ -z "$(find -L "$projects" -maxdepth 1 -type l -print -quit)" ] \
          && find -L "$projects" -mindepth 2 -name '*.jsonl' \
            -mmin "-$session_max_age_minutes" -printf '%P\n' > "$transcripts"; then
          while IFS= read -r path; do
            session=''${path#*/}
            session=''${session%%/*}
            active["''${session%.jsonl}"]=1
          done < "$transcripts"
          while IFS= read -r -d "" dir; do
            ! busy "$dir" && [ -z "''${active["''${dir##*/}"]:-}" ] || continue
            if ! recent=$(find "$dir" -xdev -mindepth 1 -mmin "-$session_max_age_minutes" -print -quit) \
              || [ -n "$recent" ]; then
              continue
            fi
            if delete "$dir"; then
              sessions=$(( sessions + 1 ))
            else
              echo "could not remove $dir" >&2
              status=1
            fi
          done < <(
            [ ! -d "$claude_root" ] || find "$claude_root" -xdev -mindepth 2 -maxdepth 2 -type d \
              -regextype posix-extended -regex '.*/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}' \
              -user "$(id -u)" -mmin "+$session_max_age_minutes" -print0
          )
          echo "removed the temporary files of $sessions Claude sessions idle for ${toString cfg.claudeSessionMaxAgeDays} days"
        else
          echo "could not read Claude's transcripts, so its sessions are kept" >&2
          status=1
        fi
      ''}
      echo "removed $leftovers empty nix-develop directories"
      echo "emptied $emptied nix-shell directories unchanged for ${toString cfg.maxAgeDays} days, kept $kept in use or changed inside"
      echo "removed $removed directories empty for ${toString cfg.emptyMaxAgeDays} days"
      exit "$status"
    '';
  };
in {
  options.services.nix-shell-temp-trim = {
    enable = lib.mkEnableOption "daily emptying of the temporary directories nix develop leaves behind";

    maxAgeDays = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2;
      description = "Empty directories in which nothing changed for this many days.";
    };

    emptyMaxAgeDays = lib.mkOption {
      type = lib.types.ints.positive;
      default = 10;
      description = "Remove directories that have been empty for this many days.";
    };

    claudeSessionMaxAgeDays = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = null;
      description = "Remove the temporary files of Claude Code sessions in which nothing changed for this many days, transcript included. Null keeps them.";
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isLinux) {
    home.packages = [trim];

    systemd.user.services.nix-shell-temp-trim = {
      Unit.Description = "Empty the temporary directories nix develop left behind";
      Service = {
        Type = "oneshot";
        ExecStart = lib.getExe trim;
        Nice = 15;
        IOSchedulingClass = "idle";
      };
    };

    systemd.user.timers.nix-shell-temp-trim = {
      Unit.Description = "Daily cleanup after nix develop";
      Timer = {
        OnCalendar = "*-*-* 03:45:00";
        Persistent = true;
        Unit = "nix-shell-temp-trim.service";
      };
      Install.WantedBy = ["timers.target"];
    };
  };
}
