# Stops a real k3s beside a container of the host's own, as on the servers that
# also run other services, and starts it again. The host's container must not
# notice, and nothing of k3s may stay but its files.
{pkgs}: let
  image = pkgs.dockerTools.buildLayeredImage {
    name = "test.local/web";
    tag = "local";
    contents = [pkgs.busybox];
    config.Entrypoint = ["/bin/busybox"];
  };
  # Holds the namespaces of a pod, so it has to keep running.
  pause = pkgs.dockerTools.buildLayeredImage {
    name = "test.local/pause";
    tag = "local";
    contents = [pkgs.tini pkgs.busybox];
    config.Entrypoint = ["/bin/tini" "--" "/bin/sleep" "inf"];
  };
  web = "httpd -f -p 8080 -h /etc";
  manifest = pkgs.writeText "web.yaml" ''
    apiVersion: v1
    kind: Pod
    metadata:
      name: web
      labels: {app: web}
    spec:
      terminationGracePeriodSeconds: 1
      containers:
      - name: web
        image: test.local/web:local
        imagePullPolicy: Never
        args: ["httpd", "-f", "-p", "8080", "-h", "/"]
        ports:
        - containerPort: 8080
          hostPort: 8088
        volumeMounts:
        - {name: data, mountPath: /data}
      volumes:
      - name: data
        emptyDir: {medium: Memory}
    ---
    apiVersion: v1
    kind: Service
    metadata:
      name: web
    spec:
      selector: {app: web}
      type: NodePort
      ports:
      - {port: 80, targetPort: 8080, nodePort: 30080}
    ---
    apiVersion: networking.k8s.io/v1
    kind: NetworkPolicy
    metadata:
      name: web
    spec:
      podSelector: {matchLabels: {app: web}}
      ingress:
      - ports:
        - port: 8080
  '';
in
  pkgs.testers.runNixOSTest {
    name = "k3s-stopped";
    node.pkgs = pkgs.lib.mkForce pkgs;
    nodes.machine = {
      config,
      lib,
      pkgs,
      ...
    }: {
      imports = [../../modules/nixos/virtualisation/k3s/default.nix];
      # The production module takes these from the flake.
      _module.args = {
        hostK8sRole = null;
        inventory = null;
      };
      virtualisation = {
        cores = 4;
        memorySize = 3072;
        diskSize = 6144;
        docker.enable = true;
        podman.enable = true;
      };
      k3s = {
        enable = lib.mkDefault true;
        # Embedded etcd, as on the servers.
        clusterInit = true;
        selfFence.enable = false;
        extraFlags = ["--pause-image test.local/pause:local"];
      };
      # No time server here. The unit itself is not under test.
      systemd.services.k3s-clock-sanity.script = lib.mkIf config.k3s.enable (lib.mkForce "true");
      services.k3s = lib.mkIf config.k3s.enable {
        images = [image pause];
        disable = ["coredns" "local-storage" "metrics-server" "servicelb" "traefik"];
      };
      # The host's own rule beside those of k3s.
      networking.firewall.extraCommands = ''
        iptables -w -A nixos-fw -p tcp --dport 4242 -m comment --comment "host rule" -j nixos-fw-accept
      '';
      environment.systemPackages = [pkgs.curl pkgs.iptables pkgs.nftables];
      specialisation.stopped.configuration.k3s = {
        enable = false;
        stopped.enable = true;
      };
      system.switch.enable = true;
    };
    testScript = ''
      import re

      switch = "/run/booted-system/specialisation/stopped/bin/switch-to-configuration test"
      back = "/run/booted-system/bin/switch-to-configuration test"
      kubectl = "k3s kubectl"
      own = "${pkgs.curl}/bin/curl --silent --fail --max-time 5 http://127.0.0.1:9000/hostname"
      # Through the bridge and out again, as an application's own requests go.
      outward = "podman exec own /bin/busybox wget -q -T 5 -O- http://192.0.2.1:8000/"


      def rules():
          return machine.succeed("iptables-save; ip6tables-save")


      def files():
          return machine.succeed(
              "sha256sum /var/lib/rancher/k3s/server/token /var/lib/rancher/k3s/server/tls/server-ca.crt"
              " && test -s /var/lib/rancher/k3s/server/db/etcd/member/snap/db"
          )


      machine.wait_for_unit("multi-user.target")
      machine.succeed("hostname > /etc/own-hostname")
      # Somewhere else to reach: a namespace behind a network of its own.
      machine.succeed(
          "ip netns add outside; ip link add out0 type veth peer name eth0 netns outside;"
          " ip addr add 192.0.2.254/24 dev out0; ip link set out0 up;"
          " ip -n outside addr add 192.0.2.1/24 dev eth0; ip -n outside link set eth0 up;"
          " mkdir -p /tmp/outside; echo outside > /tmp/outside/index.html;"
          " systemd-run --unit outside --property NetworkNamespacePath=/run/netns/outside"
          " ${pkgs.busybox}/bin/busybox httpd -f -p 8000 -h /tmp/outside"
      )
      machine.succeed(
          "podman load < ${image}; podman network create own;"
          " podman run --detach --name own --network own --publish 127.0.0.1:9000:8080"
          " --hostname own test.local/web:local ${web}"
      )
      machine.wait_until_succeeds(own, timeout=60)
      assert "outside" in machine.succeed(outward)

      machine.wait_for_unit("k3s.service")
      machine.wait_until_succeeds(f"{kubectl} get serviceaccount default", timeout=180)
      machine.succeed(f"{kubectl} apply -f ${manifest}")
      machine.succeed(f"{kubectl} wait --for=condition=Ready pod/web --timeout=240s")
      address = machine.succeed(f"{kubectl} get service web -o jsonpath={{.spec.clusterIP}}").strip()
      machine.wait_until_succeeds(f"curl -s -o /dev/null --max-time 5 http://{address}/", timeout=60)
      machine.wait_until_succeeds("iptables -S KUBE-ROUTER-INPUT", timeout=60)
      machine.succeed(own)
      before = files()
      for name in ["KUBE-SERVICES", "CNI-HOSTPORT-DNAT", "FLANNEL-FWD", "host rule"]:
          assert name in rules(), f"{name} is missing while k3s runs"
      assert machine.succeed("cat /proc/sys/net/ipv4/conf/all/route_localnet").strip() == "1"

      with subtest("An attached volume refuses the switch"):
          machine.succeed(
              "truncate -s 64M /tmp/volume; ${pkgs.e2fsprogs}/bin/mkfs.ext4 -q /tmp/volume;"
              " loop=$(losetup --find --show /tmp/volume); mkdir -p /dev/longhorn /mnt/volume;"
              " cp --archive $loop /dev/longhorn/pvc-test; mount /dev/longhorn/pvc-test /mnt/volume"
          )
          output = machine.fail(f"{switch} 2>&1")
          assert "/dev/longhorn/pvc-test" in output, output
          machine.succeed("systemctl is-active k3s.service")
          machine.succeed("umount /mnt/volume")

      with subtest("A running self-fence agent refuses the switch"):
          machine.succeed("systemd-run --unit node-self-fence ${pkgs.coreutils}/bin/sleep inf")
          output = machine.fail(f"{switch} 2>&1")
          assert "node-self-fence still runs" in output, output
          machine.succeed("systemctl is-active k3s.service")
          machine.succeed("systemctl stop node-self-fence")

      # From here to the end the host's container answers and reaches the outside
      # all the time, and is the same process.
      pid = machine.succeed("podman inspect own --format '{{.State.Pid}}'")
      machine.succeed(
          "systemd-run --unit watch-own --setenv PATH=/run/booted-system/sw/bin ${pkgs.bash}/bin/bash -c"
          f" 'while :; do {own} >/dev/null && echo ok || echo LOST; {outward} >/dev/null && echo ok || echo CUT;"
          " sleep 0.2; done > /tmp/watch'"
      )


      def undisturbed():
          assert pid == machine.succeed("podman inspect own --format '{{.State.Pid}}'")
          machine.succeed("systemctl is-active watch-own")
          watched = machine.succeed("cat /tmp/watch").split()
          assert len(watched) > 10 and set(watched) == {"ok"}, watched

      with subtest("Stopping leaves nothing in the running system"):
          machine.succeed(f"{switch} >&2")
          machine.succeed("systemctl is-active k3s-remove-leftovers.service")
          machine.fail("systemctl is-active k3s.service")
          machine.fail("pgrep -f /run/k3s/containerd")
          machine.fail("ip link show cni0")
          machine.fail("ip link show flannel.1")
          machine.fail("ip netns list | grep cni-")
          machine.fail("grep -E ' /(run/k3s|var/lib/kubelet)/' /proc/self/mountinfo")
          left = [line for line in rules().splitlines() if re.search(r"KUBE|CNI-|FLANNEL|flannel|cni0", line)]
          assert not left, "\n".join(left)
          assert machine.succeed("cat /proc/sys/net/ipv4/conf/all/route_localnet").strip() == "0"

      with subtest("The host's own services did not notice"):
          assert "host rule" in rules()
          machine.succeed("iptables -C INPUT -j nixos-fw")
          machine.succeed("iptables -C DOCKER-USER -j RETURN || iptables -S DOCKER-USER")
          undisturbed()
          assert before == files()

      with subtest("Another run changes nothing"):
          now = machine.succeed("iptables -S; iptables -t nat -S")
          machine.succeed("systemctl restart k3s-remove-leftovers.service")
          assert now == machine.succeed("iptables -S; iptables -t nat -S")

      with subtest("k3s starts again with its data"):
          machine.succeed(f"{back} >&2")
          machine.wait_for_unit("k3s.service")
          machine.wait_until_succeeds(
              f"{kubectl} get pod web -o jsonpath={{.status.containerStatuses[0].restartCount}} | grep -v '^0'",
              timeout=240,
          )
          machine.succeed(f"{kubectl} wait --for=condition=Ready pod/web --timeout=240s")
          machine.wait_until_succeeds(f"curl -s -o /dev/null --max-time 5 http://{address}/", timeout=60)
          undisturbed()
    '';
  }
