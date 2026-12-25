# The runner hold (ADR-0106) with the production units: the Docker runner and
# the Podman runner beside both dedicated engines, the game signal and the
# start gates. It does not register with Forgejo: the runner processes are
# stand-ins that stop on SIGTERM, or wait while the fixture blocks their stop.
{pkgs}: let
  unusedSecrets = pkgs.writeText "forgejo-runner-hold-secrets" "fixture-only";
  registrationToken = pkgs.writeText "forgejo-runner-hold-registration-token" "unused-fixture-token";
  runners = ["forgejo-actions-runner" "forgejo-podman-runner"];
in
  pkgs.testers.runNixOSTest {
    name = "forgejo-runner-hold";
    nodes.machine = {lib, ...}: {
      imports = [../../modules/nixos/services/forgejo-actions-runner];
      options.sops.secrets = lib.mkOption {
        type = lib.types.attrs;
        default = {};
      };
      config = {
        system.stateVersion = "25.11";
        users.groups.game-fixture = {};
        users.users.game-fixture = {
          isSystemUser = true;
          group = "game-fixture";
        };
        virtualisation = {
          memorySize = 3072;
          cores = 2;
          diskSize = 6144;
          docker.enable = true;
        };
        services.gameSignal = {
          enable = true;
          user = "game-fixture";
          wineArgv0Basenames = ["HeroesOfTheStorm_x64.exe"];
          processNames = ["reaper"];
          streamUdpPorts = [47998];
          sampleSeconds = 1;
          cooldownSeconds = 3;
        };
        services.forgejo-actions-runner = {
          enable = true;
          name = "hold-fixture";
          labels = ["fixture:docker://example.invalid/unused:local"];
          secretsFile = unusedSecrets;
          isolatedDocker.enable = true;
          resourcePolicy = {
            memoryHigh = "1800M";
            memoryMax = "2200M";
          };
          runnerHold = {
            game.enable = true;
            sampleSeconds = 1;
          };
          shutdownTimeoutSeconds = 20;
          podmanCanary = {
            enable = true;
            registrationTokenFile = toString registrationToken;
            labels = ["podman-fixture:docker://example.invalid/unused:local"];
          };
        };
        # Keep the production units and dependencies while bypassing remote
        # runner registration.
        systemd.services = lib.mkMerge [
          (lib.genAttrs runners (_: {
            preStart = lib.mkForce "";
            script = lib.mkForce ''
              trap 'while test -e /run/fixture-runner-block-stop; do sleep 1; done; exit 0' TERM
              # Answers a pause as the patched runner does; a job is a file.
              while :; do
                tasks=0
                test ! -e /run/fixture-runner-busy || tasks=1
                if test -e "$FORGEJO_RUNNER_PAUSE_FILE"; then
                  systemd-notify --status="paused tasks=$tasks"
                else
                  systemd-notify --status=polling
                fi
                sleep 1
              done
            '';
            # systemd-notify is a child of the stand-in, not its main process.
            serviceConfig.NotifyAccess = lib.mkForce "all";
          }))
          # A stop that outlives its timeout ends failed, as on 2026-10-31.
          {forgejo-podman-runner.serviceConfig.TimeoutStopSec = lib.mkForce "5s";}
        ];
        environment.systemPackages = [pkgs.docker pkgs.procps pkgs.python3];
      };
    };
    testScript = ''
      state = "/run/forgejo-runner-hold/runners"
      runners = ["forgejo-actions-runner.service", "forgejo-podman-runner.service"]
      all_active = " && ".join(f"systemctl is-active --quiet {unit}" for unit in runners)
      all_inactive = " && ".join(f"test $(systemctl show -p ActiveState --value {unit}) = inactive" for unit in runners)
      all_held = " && ".join(f"test -e {state}/{unit}/held" for unit in runners)
      none_held = " && ".join(f"test ! -e {state}/{unit}/held" for unit in runners)
      apis_active = "systemctl is-active --quiet forgejo-runner-docker.service forgejo-runner-podman.service"

      def game_on(kind):
          if kind == "wine":
              machine.succeed("cp ${pkgs.bash}/bin/bash /run/wine64-preloader")
              machine.succeed("systemd-run --unit=fixture-game --property=User=game-fixture ${pkgs.bash}/bin/bash -c \"exec -a HeroesOfTheStorm_x64.exe /run/wine64-preloader -c 'while :; do ${pkgs.coreutils}/bin/sleep 1; done'\"")
          elif kind == "steam":
              machine.succeed("cp ${pkgs.bash}/bin/bash /run/reaper")
              machine.succeed("systemd-run --unit=fixture-game --property=User=game-fixture /run/reaper -c 'while :; do ${pkgs.coreutils}/bin/sleep 1; done'")
          else:
              # A stream server's video port, bound by another account.
              machine.succeed("systemd-run --unit=fixture-game --property=DynamicUser=yes ${pkgs.python3}/bin/python3 -c 'import socket, time; s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind((\"0.0.0.0\", 47998)); time.sleep(3600)'")

      def game_off():
          machine.succeed("systemctl stop fixture-game.service")

      machine.start()
      machine.wait_for_unit("multi-user.target")
      assert not any("Found ordering cycle" in line for line in machine.full_console_log)
      machine.wait_until_succeeds(all_active, timeout=90)
      machine.succeed("systemctl is-active --quiet forgejo-runner-hold.service game-signal.service")
      machine.succeed(apis_active)
      machine.succeed("test ! -e /run/game-signal/active")
      assert machine.succeed("stat -c %a /run/game-signal").strip() == "755"
      assert machine.succeed("stat -c %a /run/forgejo-runner-hold").strip() == "700"

      with subtest("each kind of game holds every runner, and its end starts them again"):
          for kind in ("wine", "steam", "stream"):
              game_on(kind)
              machine.wait_until_succeeds("test -e /run/game-signal/active", timeout=15)
              machine.wait_until_succeeds(all_held, timeout=15)
              machine.wait_until_succeeds(all_inactive, timeout=30)
              # The engines stay up; only admission stops.
              machine.succeed(apis_active)
              for unit in runners:
                  assert machine.succeed(f"systemctl show -p Result --value {unit}").strip() == "success"
              game_off()
              machine.wait_until_succeeds("test ! -e /run/game-signal/active", timeout=20)
              machine.wait_until_succeeds(all_active, timeout=30)
              machine.wait_until_succeeds(none_held, timeout=15)
          machine.succeed("journalctl -u game-signal.service | grep -q 'event=game_started reason=wine:HeroesOfTheStorm_x64.exe'")
          machine.succeed("journalctl -u game-signal.service | grep -q 'event=game_started reason=process:reaper'")
          machine.succeed("journalctl -u game-signal.service | grep -q 'event=game_started reason=stream:47998'")
          machine.succeed("journalctl -u forgejo-runner-hold.service | grep -q 'event=hold reason=game'")
          machine.succeed("journalctl -u forgejo-runner-hold.service | grep -q 'event=release'")

      with subtest("the start gate refuses a start during a game and the hold starts it after"):
          game_on("wine")
          machine.wait_until_succeeds(all_inactive, timeout=30)
          machine.succeed("rm /run/forgejo-runner-hold/runners/forgejo-podman-runner.service/held")
          # The gate refuses the start, and systemctl start exits 0. If the
          # hold samples while the gate runs, it sees the runner activating
          # during a game and stops it, which cancels the start job: then
          # systemctl start fails. Either way the runner ends inactive and
          # held. The runner must never have become active: the hold's stop
          # alone would also leave it inactive and held.
          entered = "systemctl show -p ActiveEnterTimestampMonotonic --value forgejo-podman-runner.service"
          before = machine.succeed(entered).strip()
          machine.execute("systemctl start forgejo-podman-runner.service")
          machine.wait_until_succeeds("test $(systemctl show -p ActiveState --value forgejo-podman-runner.service) = inactive", timeout=15)
          machine.wait_until_succeeds(f"test -e {state}/forgejo-podman-runner.service/held", timeout=15)
          assert machine.succeed(entered).strip() == before, "the runner started during a game"
          game_off()
          machine.wait_until_succeeds(all_active, timeout=30)
          machine.wait_until_succeeds(none_held, timeout=15)

      with subtest("a stop that timed out is reset and started after the game"):
          machine.succeed("touch /run/fixture-runner-block-stop")
          game_on("wine")
          machine.wait_until_succeeds("test $(systemctl show -p ActiveState --value forgejo-podman-runner.service) = failed", timeout=30)
          assert machine.succeed("systemctl show -p Result --value forgejo-podman-runner.service").strip() == "timeout"
          machine.succeed("rm /run/fixture-runner-block-stop")
          machine.wait_until_succeeds(all_inactive.replace("forgejo-podman-runner.service) = inactive", "forgejo-podman-runner.service) = failed"), timeout=30)
          game_off()
          machine.wait_until_succeeds(all_active, timeout=30)
          machine.wait_until_succeeds(none_held, timeout=15)
          machine.succeed("journalctl -u forgejo-runner-hold.service | grep -q 'event=runner_start_requested runner_unit=forgejo-podman-runner.service active_state=failed result=timeout'")

      with subtest("a runner the operator stopped stays stopped"):
          machine.succeed("systemctl stop forgejo-podman-runner.service")
          machine.succeed("sleep 5")
          assert machine.succeed("systemctl show -p ActiveState --value forgejo-podman-runner.service").strip() == "inactive"
          machine.succeed(f"test ! -e {state}/forgejo-podman-runner.service/held")
          machine.succeed("systemctl start forgejo-podman-runner.service")
          machine.wait_until_succeeds(all_active, timeout=30)

      with subtest("a restarted hold keeps its runners held and releases them"):
          game_on("wine")
          machine.wait_until_succeeds(all_inactive, timeout=30)
          machine.succeed("systemctl restart forgejo-runner-hold.service game-signal.service")
          machine.succeed("sleep 3")
          machine.succeed(all_inactive)
          game_off()
          machine.wait_until_succeeds(all_active, timeout=30)
          machine.wait_until_succeeds(none_held, timeout=15)

      with subtest("losing the hold or the signal stops no runner"):
          machine.succeed("systemctl stop forgejo-runner-hold.service")
          machine.succeed("sleep 3")
          machine.succeed(all_active)
          machine.succeed(apis_active)
          machine.succeed("systemctl start forgejo-runner-hold.service")
          # An unavailable game signal counts as a game.
          machine.succeed("systemctl stop game-signal.service")
          machine.wait_until_succeeds(all_inactive, timeout=30)
          machine.succeed("journalctl -u forgejo-runner-hold.service | grep -q 'event=hold reason=game_signal_unavailable'")
          machine.succeed("systemctl start game-signal.service")
          machine.wait_until_succeeds(all_active, timeout=30)

      # nixfleet's view (nix-packages ADR-0017): start records, the non-root
      # status and the restart once the runners are idle.
      def runner_status():
          rows = machine.succeed("su -s /bin/sh nobody -c nixfleet-runner-status").splitlines()
          return {row.split("\t")[2]: row.split("\t") for row in rows if row.startswith("unit\t")}

      with subtest("each tracked unit records its start, readable without root"):
          tracked = runners + ["forgejo-runner-docker.service", "forgejo-runner-resource-policy.service"]
          machine.wait_until_succeeds(" && ".join(f"test -f /run/nixfleet-runners/started/{unit}" for unit in tracked), timeout=30)
          units = runner_status()
          for unit in tracked:
              assert units[unit][3] == "active" and units[unit][5] == "no", units[unit]

      with subtest("the hold's reason explains a stopped runner"):
          game_on("wine")
          machine.wait_until_succeeds(all_inactive, timeout=30)
          units = runner_status()
          for unit in runners:
              assert units[unit][8] == "held by the runner hold (game); it starts when that ends", units[unit]
          game_off()
          machine.wait_until_succeeds(all_active, timeout=30)
          machine.wait_until_succeeds(none_held, timeout=15)

      with subtest("a changed definition is flagged and restarted once its jobs finish"):
          machine.succeed("mkdir -p /run/systemd/system/forgejo-podman-runner.service.d")
          machine.succeed("printf '[Service]\\nEnvironment=FIXTURE_CHANGE=1\\n' > /run/systemd/system/forgejo-podman-runner.service.d/fixture.conf")
          machine.succeed("systemctl daemon-reload")
          units = runner_status()
          assert units["forgejo-podman-runner.service"][5:7] == ["yes", "started from an older definition"], units
          assert units["forgejo-actions-runner.service"][5] == "no"
          before = machine.succeed("systemctl show -p InvocationID --value forgejo-actions-runner.service")
          machine.succeed("systemctl start forgejo-runner-restart.service")
          result = machine.succeed("cat /run/nixfleet-runners/restart")
          assert "status=done" in result and "unit=forgejo-podman-runner.service" in result, result
          assert runner_status()["forgejo-podman-runner.service"][5] == "no"
          assert machine.succeed("systemctl show -p InvocationID --value forgejo-actions-runner.service") == before
          machine.succeed("systemctl start forgejo-runner-restart.service")
          assert "status=nothing" in machine.succeed("cat /run/nixfleet-runners/restart")

      with subtest("a restart waits for a paused runner's job, and only pauses what it touches"):
          pause = "/run/nixfleet-runners/paused"
          machine.succeed("mkdir -p /run/systemd/system/forgejo-actions-runner.service.d")
          machine.succeed("printf '[Service]\\nEnvironment=FIXTURE_CHANGE=2\\n' > /run/systemd/system/forgejo-actions-runner.service.d/fixture.conf")
          machine.succeed("systemctl daemon-reload")
          before = machine.succeed("systemctl show -p InvocationID --value forgejo-actions-runner.service")
          # The stand-in gains its job at once, unlike a runner, which takes one
          # only when it polls, so let it report that it has left any last pause.
          machine.wait_until_succeeds("test $(systemctl show -p StatusText --value forgejo-actions-runner.service) = polling", timeout=15)
          machine.succeed("touch /run/fixture-runner-busy")
          machine.succeed("systemctl start --no-block forgejo-runner-restart.service")
          machine.wait_until_succeeds("grep -qx 'reason=job_running unit=forgejo-actions-runner.service' /run/nixfleet-runners/restart", timeout=30)
          machine.succeed(f"test -e {pause}/forgejo-actions-runner.service")
          machine.succeed(f"test ! -e {pause}/forgejo-podman-runner.service")
          assert machine.succeed("systemctl show -p InvocationID --value forgejo-actions-runner.service") == before
          assert machine.succeed("systemctl show -p StatusText --value forgejo-actions-runner.service").strip() == "paused tasks=1"
          machine.succeed("rm /run/fixture-runner-busy")
          machine.wait_until_succeeds("grep -qx status=done /run/nixfleet-runners/restart", timeout=60)
          machine.wait_until_succeeds(f"test ! -e {pause}/forgejo-actions-runner.service", timeout=15)
          assert machine.succeed("systemctl show -p InvocationID --value forgejo-actions-runner.service") != before

      with subtest("the runner's first state directory moves while the runner is stopped"):
          old, new = "/var/lib/forgejo", "/var/lib/forgejo-actions-runner"
          unit = "forgejo-actions-runner.service"
          migration = "forgejo-runner-state-migration.service"

          def seed():
              # As the module left it, with the runner that made it still running.
              machine.succeed(f"install -d -m 0750 -o forgejo-runner -g forgejo-runner {old} {old}/runner")
              machine.succeed(f"echo registered > {old}/runner/.runner; echo hold-fixture > {old}/runner/.runner-name")
              machine.succeed(f"chown -R forgejo-runner:forgejo-runner {old}/runner")

          machine.succeed(f"test -d {new} && test ! -e {old}")
          seed()
          # As a switch starts it: the running runner keeps its files.
          before = machine.succeed(f"systemctl show -p InvocationID --value {unit}")
          machine.succeed(f"systemctl start {migration}")
          machine.succeed(f"test -f {old}/runner/.runner")
          assert machine.succeed(f"systemctl show -p InvocationID --value {unit}") == before
          # A restart moves them between the stop and the start.
          machine.succeed(f"systemctl restart {unit}")
          machine.succeed(f"systemctl is-active --quiet {unit}")
          machine.succeed(f"grep -qx registered {new}/.runner && test ! -e {old}")
          assert machine.succeed(f"stat -c %U:%G:%a {new}").strip() == "forgejo-runner:forgejo-runner:750"
          assert machine.succeed(f"readlink /proc/$(systemctl show -p MainPID --value {unit})/cwd").strip() == new
          # A crash restarts the runner past the same step.
          seed()
          machine.succeed(f"rm {new}/.runner {new}/.runner-name")
          machine.succeed(f"systemctl kill -s KILL {unit}")
          machine.wait_until_succeeds(f"test -f {new}/.runner && test ! -e {old} && systemctl is-active --quiet {unit}", timeout=60)
          # With files in both, nothing moves and the runner does not start.
          seed()
          machine.fail(f"systemctl restart {unit}")
          machine.succeed(f"test -f {old}/runner/.runner && test -f {new}/.runner")
          assert machine.succeed(f"systemctl show -p ActiveState --value {unit}").strip() == "inactive"
          assert machine.succeed(f"systemctl show -p ActiveState --value {migration}").strip() == "failed"
          machine.succeed(f"rm -r {old}")
          machine.succeed(f"systemctl start {unit}")
          machine.succeed(f"systemctl is-active --quiet {unit}")

      with subtest("a pause ends with the unit, however it ends"):
          machine.succeed("mkdir -p /run/systemd/system/forgejo-actions-runner.service.d")
          machine.succeed("printf '[Service]\\nEnvironment=FIXTURE_CHANGE=3\\n' > /run/systemd/system/forgejo-actions-runner.service.d/fixture-kill.conf")
          machine.succeed("systemctl daemon-reload")
          # The stand-in gains its job at once, unlike a runner, which takes one
          # only when it polls, so let it report that it has left any last pause.
          machine.wait_until_succeeds("test $(systemctl show -p StatusText --value forgejo-actions-runner.service) = polling", timeout=15)
          machine.succeed("touch /run/fixture-runner-busy")
          machine.succeed("systemctl start --no-block forgejo-runner-restart.service")
          machine.wait_until_succeeds(f"test -e {pause}/forgejo-actions-runner.service", timeout=30)
          machine.succeed("systemctl kill -s KILL forgejo-runner-restart.service")
          machine.wait_until_succeeds(f"test ! -e {pause}/forgejo-actions-runner.service", timeout=30)
          machine.succeed("rm /run/fixture-runner-busy")
    '';
  }
