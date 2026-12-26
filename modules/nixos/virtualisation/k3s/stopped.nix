# A host that was a k3s node and keeps the cluster's data. k3s and its helpers
# are off, and what a stopped k3s leaves in the running system is removed:
# k3s.service ends without its containers, and neither its interfaces nor its
# packet filter rules go with it. Nothing on the disks is touched, so turning
# k3s on again brings the node back.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.k3s.stopped;
  volumesDetached = pkgs.writeShellApplication {
    name = "k3s-volumes-detached";
    text = builtins.readFile ./volumes-detached.sh;
  };
  removeLeftovers = pkgs.writeShellApplication {
    name = "k3s-remove-leftovers";
    runtimeInputs = [
      volumesDetached
      config.networking.firewall.package
      config.systemd.package
      pkgs.coreutils
      pkgs.gawk
      pkgs.gnugrep
      pkgs.gnused
      pkgs.iproute2
      pkgs.ipset
      pkgs.procps
      pkgs.util-linux
    ];
    text = builtins.readFile ./remove-leftovers.sh;
  };
in {
  options.k3s.stopped.enable = lib.mkEnableOption ''
    the state of a former k3s node whose data is kept. Cannot be combined with
    k3s.enable'';

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !config.k3s.enable && !config.services.k3s.enable;
        message = "k3s.stopped.enable on ${config.networking.hostName} needs k3s to be off.";
      }
    ];

    # The kubelet and the k3s module set these only while they run. Without them
    # a host stands still after a kernel panic instead of rebooting.
    boot.kernel.sysctl = {
      "kernel.panic" = lib.mkDefault 10;
      "kernel.panic_on_oops" = lib.mkDefault 1;
    };
    systemd.settings.Manager.RebootWatchdogSec = config.k3s.rebootWatchdogSec;

    # Before anything is stopped. The switch would end k3s and later the
    # containers that serve the attached volumes. And a server that runs the
    # self-fence agent reboots itself, volumes and other services included, once
    # so many others have stopped that the cluster has no majority.
    system.preSwitchChecks.k3s-ready-to-stop = ''
      if [[ "''${2-}" == switch || "''${2-}" == test ]]; then
        ready=1
        if ${lib.getExe' config.systemd.package "systemctl"} is-active --quiet node-self-fence.service; then
          echo "node-self-fence still runs. Stop it on every server before k3s stops on the first one:" >&2
          echo "a server left without a majority reboots itself within minutes." >&2
          ready=0
        fi
        if ! ${lib.getExe volumesDetached}; then
          echo "Detach the volumes above before k3s stops on this host." >&2
          ready=0
        fi
        [[ "$ready" == 1 ]] || exit 1
      fi
    '';

    systemd.services.k3s-remove-leftovers = {
      description = "Remove what a stopped k3s left in the running system";
      wantedBy = ["multi-user.target"];
      # A reload builds the host's own rules without those for k3s first.
      after = ["firewall.service"];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = lib.getExe removeLeftovers;
        TimeoutStartSec = "5min";
      };
    };
  };
}
