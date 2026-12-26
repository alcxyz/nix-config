# What the former k3s servers run and open once the cluster is stopped.
{
  lib,
  pkgs,
  stoppedK3sHosts,
}: let
  gone = [
    "iscsid"
    "k3s"
    "k3s-clock-sanity"
    "k3s-firewall-drop-guard"
    "k3s-network-path-audit"
    "keepalived"
    "longhorn-storage-guard"
    "node-self-fence"
  ];
  clusterPorts = [2379 2380 6443 7946 10250];
  valid = host: let
    c = host.config;
    firewall = c.networking.firewall;
  in
    lib.all (name: !(c.systemd.services ? ${name}) && !(c.systemd.timers ? ${name})) gone
    && lib.intersectLists clusterPorts firewall.allowedTCPPorts == []
    && lib.intersectLists [7946 8472] firewall.allowedUDPPorts == []
    && lib.intersectLists ["cni0" "flannel.1"] firewall.trustedInterfaces == []
    # The data stays where it is, and mounted.
    && c.fileSystems ? "/var/lib/longhorn"
    && c.systemd.services.k3s-remove-leftovers.wantedBy == ["multi-user.target"]
    && c.system.preSwitchChecks ? k3s-ready-to-stop
    # As the kubelet left them for the host's own containers and panics.
    && c.boot.kernel.sysctl."kernel.panic" == 10
    && c.boot.kernel.sysctl."net.ipv4.conf.all.forwarding" == true;
in
  assert lib.all (name: valid stoppedK3sHosts.${name} || throw "${name} still has parts of k3s") (lib.attrNames stoppedK3sHosts);
    pkgs.runCommand "k3s-stopped-contract" {} ''
      touch "$out"
    ''
