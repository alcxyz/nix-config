{
  lib,
  pkgs,
}:
if !pkgs.stdenv.hostPlatform.isLinux
then pkgs.runCommand "nix-shell-temp-trim-linux-only" {} ''touch "$out"''
else let
  config =
    (lib.evalModules {
      specialArgs = {inherit pkgs;};
      modules = [
        ../../modules/home-manager/services/nix-shell-temp-trim/default.nix
        {
          options.home.packages = lib.mkOption {
            type = lib.types.listOf lib.types.package;
            default = [];
          };
          options.systemd.user = {
            services = lib.mkOption {
              type = lib.types.attrsOf lib.types.anything;
              default = {};
            };
            timers = lib.mkOption {
              type = lib.types.attrsOf lib.types.anything;
              default = {};
            };
          };
          config.services.nix-shell-temp-trim.enable = true;
        }
      ];
    }).config;
  script = lib.getExe (lib.head config.home.packages);
in
  assert config.systemd.user.services.nix-shell-temp-trim.Service.Nice == 15;
  assert config.systemd.user.timers.nix-shell-temp-trim.Timer.Persistent;
    pkgs.runCommand "nix-shell-temp-trim-contract" {nativeBuildInputs = [pkgs.socat];} ''
      set -eu
      root="$TMPDIR/root"
      mkdir -p "$root"
      # make <name> <age of the contents> <age of the directory>
      make() {
        mkdir -p "$root/$1/cache"
        touch "$root/$1/cache/file"
        touch -d "$2" "$root/$1/cache/file" "$root/$1/cache"
        touch -d "$3" "$root/$1"
      }
      make nix-shell.old '3 days ago' '3 days ago'
      make 'nix-shell.with space' '3 days ago' '3 days ago'
      make nix-shell.young '1 day ago' '1 day ago'
      make nix-shell.changed-inside '1 day ago' '3 days ago'
      make nix-shell.open '3 days ago' '3 days ago'
      make nix-shell.cwd '3 days ago' '3 days ago'
      make nix-shell.socket '3 days ago' '3 days ago'
      make unrelated '3 days ago' '3 days ago'
      ln -s "$root/unrelated" "$root/nix-shell.link"
      ln -s "$root/unrelated/cache/file" "$root/nix-shell.old/link"
      touch -h -d '3 days ago' "$root/nix-shell.old/link"
      touch -d '3 days ago' "$root/nix-shell.old"

      # Reading a directory must not keep it, unlike with systemd-tmpfiles.
      touch -a "$root/nix-shell.old" "$root/nix-shell.old/cache"

      # Empty directories go after ten days, unless a process works in them.
      mkdir "$root/nix-shell.empty-old" "$root/nix-shell.empty-young" "$root/nix-shell.empty-cwd"
      touch -d '9 days ago' "$root/nix-shell.empty-young"

      exec 9< "$root/nix-shell.open/cache/file"
      (cd "$root/nix-shell.cwd/cache" && exec sleep 600) &
      pids=$!
      (cd "$root/nix-shell.empty-cwd" && exec sleep 600) &
      pids="$pids $!"
      socat "UNIX-LISTEN:$root/nix-shell.socket/cache/socket" - < /dev/null &
      pids="$pids $!"
      trap 'kill $pids 2>/dev/null || true' EXIT
      for _ in $(seq 50); do
        if [ -S "$root/nix-shell.socket/cache/socket" ] \
          && ls -l /proc/[0-9]*/cwd 2>/dev/null | grep -Fq "$root/nix-shell.cwd/cache" \
          && ls -l /proc/[0-9]*/cwd 2>/dev/null | grep -Fq "$root/nix-shell.empty-cwd"; then
          break
        fi
        sleep 0.1
      done
      touch -d '3 days ago' "$root/nix-shell.socket/cache/socket" \
        "$root/nix-shell.socket/cache" "$root/nix-shell.socket"
      touch -d '11 days ago' "$root/nix-shell.empty-old" "$root/nix-shell.empty-cwd"

      ${script} "$root" | tee "$TMPDIR/run.log"
      grep -Fq 'emptied 2 nix-shell directories unchanged for 2 days, kept 4 ' "$TMPDIR/run.log"
      grep -Fxq 'removed 1 directories empty for 10 days' "$TMPDIR/run.log"

      for name in old 'with space'; do
        test -d "$root/nix-shell.$name"
        test -z "$(ls -A "$root/nix-shell.$name")"
      done
      for name in nix-shell.young nix-shell.changed-inside nix-shell.open nix-shell.cwd nix-shell.socket unrelated; do
        test -e "$root/$name/cache/file"
      done
      test -S "$root/nix-shell.socket/cache/socket"
      test -L "$root/nix-shell.link"
      test ! -e "$root/nix-shell.empty-old"
      test -d "$root/nix-shell.empty-young"
      test -d "$root/nix-shell.empty-cwd"

      # The second run reads the emptied directory again and still removes it.
      touch -d '11 days ago' "$root/nix-shell.old"
      touch -a "$root/nix-shell.old"
      ${script} "$root"
      test ! -e "$root/nix-shell.old"
      test -d "$root/nix-shell.with space"
      touch "$out"
    ''
