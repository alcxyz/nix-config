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
          config.services.nix-shell-temp-trim = {
            enable = true;
            claudeSessionMaxAgeDays = 14;
          };
        }
      ];
    }).config;
  script = lib.getExe (lib.head config.home.packages);
in
  assert config.systemd.user.services.nix-shell-temp-trim.Service.Nice == 15;
  assert config.systemd.user.timers.nix-shell-temp-trim.Timer.Persistent;
    pkgs.runCommand "nix-shell-temp-trim-contract" {nativeBuildInputs = [pkgs.socat pkgs.util-linux];} ''
      set -eu
      # The job cleans only /tmp. The sandbox has one of its own, which is empty.
      [ "$NIX_BUILD_TOP" = /build ] || { echo "this check needs the Nix sandbox" >&2; exit 1; }
      root=/tmp
      test -z "$(ls -A "$root")"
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

      # A copied Nix package has read-only directories.
      chmod -R a-w "$root/nix-shell.old/cache"

      # Reading a directory must not keep it, unlike with systemd-tmpfiles.
      touch -a "$root/nix-shell.old" "$root/nix-shell.old/cache"

      # Empty directories go after ten days, unless a process works in them.
      mkdir "$root/nix-shell.empty-old" "$root/nix-shell.empty-young" "$root/nix-shell.empty-cwd"
      touch -d '9 days ago' "$root/nix-shell.empty-young"

      # What nix develop leaves goes after two days, but only while empty.
      mkdir "$root/nix-develop-1-0" "$root/nix-develop-2-0" "$root/nix-develop-3-0"
      touch "$root/nix-develop-3-0/rc"
      mkdir "$root/nix-develop-workspace"
      touch -d '3 days ago' "$root/nix-develop-1-0" "$root/nix-develop-3-0/rc" "$root/nix-develop-3-0" \
        "$root/nix-develop-workspace"

      # session <number> <age of the files> <age of the transcript, or none>
      claude="$root/claude-$(id -u)/project"
      export HOME="$TMPDIR/home"
      mkdir -p "$HOME/.claude/projects/project"
      session() {
        id="00000000-0000-0000-0000-00000000000$1"
        mkdir -p "$claude/$id/scratchpad"
        touch -d "$2" "$claude/$id/scratchpad/file"
        touch -d '15 days ago' "$claude/$id/scratchpad" "$claude/$id"
        [ "$3" = none ] || touch -d "$3" "$HOME/.claude/projects/project/$id.jsonl"
      }
      session 1 '15 days ago' '15 days ago'
      session 2 '15 days ago' none
      chmod -R a-w "$claude/$id"
      session 3 '15 days ago' '1 day ago'
      session 4 '1 day ago' '15 days ago'
      session 5 '15 days ago' '15 days ago'
      session 6 '15 days ago' none
      # An agent of session 6 wrote its own transcript lately.
      mkdir -p "$HOME/.claude/projects/project/$id/subagents"
      touch "$HOME/.claude/projects/project/$id/subagents/agent.jsonl"
      mkdir -p "$claude/not-a-session"
      touch "$claude/not-a-session/file"
      touch -d '15 days ago' "$claude/not-a-session/file" "$claude/not-a-session"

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

      # Opened only now, so that the processes above do not inherit it.
      exec 8< "$claude/00000000-0000-0000-0000-000000000005/scratchpad/file"
      ${script} | tee "$TMPDIR/run.log"
      grep -Fq 'emptied 2 nix-shell directories unchanged for 2 days, kept 4 ' "$TMPDIR/run.log"
      grep -Fxq 'removed 1 directories empty for 10 days' "$TMPDIR/run.log"

      grep -Fxq 'removed 1 empty nix-develop directories' "$TMPDIR/run.log"
      test ! -e "$root/nix-develop-1-0"
      test -d "$root/nix-develop-2-0"
      test -d "$root/nix-develop-workspace"
      test -e "$root/nix-develop-3-0/rc"
      grep -Fxq 'removed the temporary files of 2 Claude sessions idle for 14 days' "$TMPDIR/run.log"
      for n in 1 2; do test ! -e "$claude/00000000-0000-0000-0000-00000000000$n"; done
      for n in 3 4 5 6; do test -e "$claude/00000000-0000-0000-0000-00000000000$n/scratchpad/file"; done
      test -e "$claude/not-a-session/file"

      # Session 5 is idle now, but no session goes while the transcripts are
      # missing, behind a dangling symlink, empty or without one project.
      exec 8<&-
      projects="$HOME/.claude/projects"
      kept() {
        if ${script}; then exit 1; fi
        test -e "$claude/00000000-0000-0000-0000-000000000005/scratchpad/file"
      }
      mv "$projects" "$HOME/projects-away"
      kept
      ln -s "$HOME/nowhere" "$projects"
      kept
      rm "$projects"
      mkdir "$projects"
      kept
      rmdir "$projects"
      mv "$HOME/projects-away" "$projects"
      ln -s "$HOME/nowhere" "$projects/other"
      kept
      rm "$projects/other"

      # Transcripts behind symlinks protect their sessions too.
      mv "$HOME/.claude/projects/project" "$HOME/project-away"
      ln -s "$HOME/project-away" "$HOME/.claude/projects/project"
      mv "$HOME/.claude/projects" "$HOME/projects-away"
      ln -s "$HOME/projects-away" "$HOME/.claude/projects"
      ${script}
      for n in 3 4 6; do test -e "$claude/00000000-0000-0000-0000-00000000000$n/scratchpad/file"; done
      test ! -e "$claude/00000000-0000-0000-0000-000000000005"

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
      ${script}
      test ! -e "$root/nix-shell.old"
      test -d "$root/nix-shell.with space"

      # An argument changes nothing.
      make nix-shell.argument '3 days ago' '3 days ago'
      for argument in / "$root" "$root/" "$TMPDIR" ""; do
        if ${script} "$argument"; then exit 1; fi
      done
      test -e "$root/nix-shell.argument/cache/file"

      # Nothing behind a mount goes or changes, whether the mount is at, in or
      # above the directory. This runs as root of its own namespace.
      mounts="$TMPDIR/mounts"
      id=00000000-0000-0000-0000-000000000001
      # The names test how /proc/self/mountinfo writes a path.
      odd="$(printf 'nix-shell.\\040\t1\n2')"
      for dir in 'nix-shell.mount 1' "$odd" nix-shell.has-mount nix-shell.plain \
        "claude-0/plain/$id" "claude-0/has-mount/$id" "claude-0/mount/$id"; do
        mkdir -p "$mounts/$dir/inside"
        touch "$mounts/$dir/file"
        touch -d '15 days ago' "$mounts/$dir/file" "$mounts/$dir/inside" "$mounts/$dir"
      done
      mkdir "$TMPDIR/disk"
      touch -d '15 days ago' "$TMPDIR/disk/file" "$TMPDIR/disk"
      chmod a-w "$TMPDIR/disk"
      unshare --map-root-user --mount sh -euc '
        mount --bind "$1" /tmp
        for dir in "nix-shell.mount 1" "$4" nix-shell.has-mount/inside "claude-0/has-mount/$3/inside"; do
          mount --bind "$2" "/tmp/$dir"
        done
        mount --bind /tmp/claude-0/mount /tmp/claude-0/mount
        ${script}
        test ! -e "/tmp/claude-0/plain/$3"
        # Now all sessions are behind a mount.
        cp -a "/tmp/claude-0/mount/$3" /tmp/claude-0/plain/
        mount --rbind /tmp/claude-0 /tmp/claude-0
        ${script}
        test -e "/tmp/claude-0/plain/$3/file"
      ' sh "$mounts" "$TMPDIR/disk" "$id" "$odd" | tee "$TMPDIR/mounts.log"
      grep -Fq 'emptied 1 nix-shell directories unchanged for 2 days, kept 3 ' "$TMPDIR/mounts.log"
      test -e "$TMPDIR/disk/file"
      test "$(stat -c %A "$TMPDIR/disk")" = dr-xr-xr-x
      test -z "$(ls -A "$mounts/nix-shell.plain")"
      for dir in 'nix-shell.mount 1' "$odd" nix-shell.has-mount "claude-0/has-mount/$id" "claude-0/mount/$id"; do
        test -e "$mounts/$dir/file"
      done

      # The same with a symlink at any level of the path to a session that is a
      # mount. Without a symlink and a mount the session goes.
      for link in none tmp claude-0 project "$id"; do
        new="$TMPDIR/root-$link"
        mkdir -p "$new/nix" "$new/proc" "$new/dev" "$new/build" "$new/scratch"
        dir="$new"
        for part in tmp claude-0 project "$id"; do
          if [ "$part" = "$link" ]; then
            ln -s "/scratch/$part" "$dir/$part"
            dir="$new/scratch/$part"
          else
            dir="$dir/$part"
          fi
          mkdir "$dir"
        done
        touch -d '15 days ago' "$dir/file" "$dir"
        unshare --map-root-user --mount sh -euc '
          for part in nix proc dev build; do mount --rbind "/$part" "$1/$part"; done
          [ "$3" = none ] || mount --bind "$2" "$2"
          chroot "$1" ${script} || [ "$3" = tmp ]
        ' sh "$new" "$dir" "$link"
        if [ "$link" = none ]; then test ! -e "$dir"; else test -e "$dir/file"; fi
      done
      touch "$out"
    ''
