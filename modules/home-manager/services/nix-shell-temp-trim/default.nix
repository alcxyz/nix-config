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
# leave that to systemd-tmpfiles. Linux only.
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
      root=''${1:-/tmp}
      max_age_minutes=$(( ${toString cfg.maxAgeDays} * 1440 ))
      empty_max_age_minutes=$(( ${toString cfg.emptyMaxAgeDays} * 1440 ))
      emptied=0
      removed=0
      kept=0
      status=0

      # Directories in which a process has a file open, works or has bound a
      # socket. Processes that end meanwhile, and those of other users, cannot be
      # read. A socket shows its path only in /proc/net/unix.
      declare -A in_use=()
      while IFS= read -r path; do
        case "$path" in
          "$root"/nix-shell.*) ;;
          *) continue ;;
        esac
        rest=''${path#"$root"/}
        in_use["$root/''${rest%%/*}"]=1
      done < <(
        find /proc/[0-9]*/fd /proc/[0-9]*/cwd -maxdepth 1 -type l \
          -lname "$root/nix-shell.*" -printf '%l\n' 2>/dev/null || true
        sed -n 's|^[^/]*/|/|p' /proc/net/unix
      )

      while IFS= read -r -d "" dir; do
        if [ -n "''${in_use["$dir"]:-}" ]; then
          kept=$(( kept + 1 ))
          continue
        fi
        # An unreadable directory counts as recent.
        if ! recent=$(find "$dir" -xdev -mindepth 1 -mmin "-$max_age_minutes" -print -quit) \
          || [ -n "$recent" ]; then
          kept=$(( kept + 1 ))
          continue
        fi
        if find "$dir" -xdev -mindepth 1 -delete; then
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
        [ -z "''${in_use["$dir"]:-}" ] || continue
        if rmdir -- "$dir"; then
          removed=$(( removed + 1 ))
        else
          status=1
        fi
      done < <(
        find "$root" -xdev -mindepth 1 -maxdepth 1 -type d -name 'nix-shell.*' \
          -user "$(id -u)" -mmin "+$empty_max_age_minutes" -empty -print0
      )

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
