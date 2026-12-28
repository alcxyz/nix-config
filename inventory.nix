{
  roles = {
    workstation = {
      homePackageSet = "workstation";
      systemPackageSet = "workstation";
      workspaceProfiles = ["base" "infra-admin" "platform" "apps" "tools" "personal" "sites" "orgs" "forks" "clones"];
      sourceWorkspace = true;
      # Someone may be using the host: nixfleet asks its reboot guard first.
      interactive = true;
    };

    nuc = {
      homePackageSet = "nuc";
      systemPackageSet = "server";
      workspaceProfiles = ["base" "infra-admin"];
    };

    k8s-worker = {
      homePackageSet = "server";
      systemPackageSet = "server";
      workspaceProfiles = ["base" "infra-admin"];
    };

    laptop-workstation = {
      homePackageSet = "workstation";
      systemPackageSet = "workstation";
      workspaceProfiles = ["base" "infra-admin" "platform" "apps" "tools" "personal" "sites" "orgs" "forks" "clones"];
      sourceWorkspace = true;
      interactive = true;
    };

    family-gaming = {
      homePackageSet = "family-gaming";
      systemPackageSet = "workstation";
      workspaceProfiles = [];
      interactive = true;
    };

    # Single-board TV appliances built from the nixbox-direct-client profile.
    tv-client = {
      homePackageSet = "embedded";
      systemPackageSet = "embedded";
      workspaceProfiles = [];
    };

    mac = {
      homePackageSet = "mac";
      systemPackageSet = "mac";
      workspaceProfiles = ["base" "infra-admin" "platform" "apps" "tools" "personal" "sites" "orgs" "forks" "clones"];
      sourceWorkspace = true;
    };
  };

  k8sRoles = {
    agent = {
      role = "agent";
      schedulable = true;
      extraFlags = [
        "--node-label=workload-class=ephemeral"
      ];
    };

    stable-agent = {
      role = "agent";
      schedulable = true;
      extraFlags = [
        "--node-label=workload-class=stable"
      ];
    };

    server-worker = {
      role = "server";
      schedulable = true;
      maxPods = 200;
      extraFlags = [
        "--disable=coredns"
        "--node-label=workload-class=stable"
      ];
    };

    server-control-plane = {
      role = "server";
      schedulable = false;
      extraFlags = [
        "--node-taint=node-role.kubernetes.io/control-plane=true:NoSchedule"
      ];
    };
  };

  hosts = {
    xyz = {
      system = "x86_64-linux";
      platform = "nixos";
      role = "workstation";
      k8sRole = null;
      configuration = ./hosts/xyz/configuration.nix;
      # SSH clients get `xyz-lan` for this address; the bare name resolves
      # over NetBird.
      lanSshHostname = "192.168.1.10";
      osIcon = "";
    };

    nux = {
      system = "x86_64-linux";
      platform = "nixos";
      role = "nuc";
      k8sRole = null;
      # The forge, the sign-in service and most apps run here: nixfleet asks
      # its reboot guard first, which names what goes down.
      rebootGuard = true;
      sshHostname = "192.168.1.15";
      configuration = ./hosts/nux/configuration.nix;
      osIcon = "";
    };

    nex = {
      system = "x86_64-linux";
      platform = "nixos";
      role = "nuc";
      k8sRole = null;
      sshHostname = "192.168.1.16";
      configuration = ./hosts/nex/configuration.nix;
      osIcon = "";
    };

    xev = {
      system = "x86_64-linux";
      platform = "nixos";
      role = "k8s-worker";
      k8sRole = null;
      sshHostname = "192.168.1.13";
      configuration = ./hosts/xev/configuration.nix;
      osIcon = "";
    };

    xps = {
      system = "x86_64-linux";
      platform = "nixos";
      role = "laptop-workstation";
      k8sRole = null;
      sshHostname = "192.168.1.14";
      configuration = ./hosts/xps/configuration.nix;
      osIcon = "";
    };

    madsil = {
      system = "x86_64-linux";
      platform = "nixos";
      role = "family-gaming";
      k8sRole = null;
      sshHostname = "100.82.58.0";
      systemSshUser = "alc";
      systemUseRemoteSudo = true;
      forwardAgent = true;
      deployAll = false;
      skipManagedUserSshSecrets = true;
      configuration = ./hosts/madsil/configuration.nix;
      osIcon = "";
    };

    rpi0 = {
      system = "aarch64-linux";
      platform = "nixos";
      role = "tv-client";
      k8sRole = null;
      sshHostname = "192.168.1.3";
      # One of the network's two DNS servers, at this address; deploy switches
      # them one at a time behind a DNS check.
      dnsAddress = "192.168.1.3";
      configuration = ./hosts/rpi0/configuration.nix;
      osIcon = "";
    };

    rpi1 = {
      system = "aarch64-linux";
      platform = "nixos";
      role = "tv-client";
      k8sRole = null;
      skipManagedUserSshSecrets = true;
      # One of the network's two DNS servers, at this address; deploy switches
      # them one at a time behind a DNS check.
      dnsAddress = "192.168.1.4";
      configuration = ./hosts/rpi1/configuration.nix;
      osIcon = "";
    };

    rpi2 = {
      system = "aarch64-linux";
      platform = "nixos";
      role = "tv-client";
      k8sRole = null;
      deployAll = false;
      skipManagedUserSshSecrets = true;
      configuration = ./hosts/rpi2/configuration.nix;
      osIcon = "";
    };

    rpi3 = {
      system = "aarch64-linux";
      platform = "nixos";
      role = "tv-client";
      k8sRole = null;
      deployAll = false;
      skipManagedUserSshSecrets = true;
      configuration = ./hosts/rpi3/configuration.nix;
      osIcon = "";
    };

    mac = {
      system = "aarch64-darwin";
      platform = "darwin";
      role = "mac";
      # Directory-service aliases may differ, but the local UID, home
      # ownership, login shell, and $USER remain tied to this short record
      # name. Nix and Home Manager must manage the canonical account.
      accountUsername = "alc";
      accountHomeDirectory = "/Users/alc";
      k8sRole = null;
      aliases = ["AM-VYH2F56CR6"];
      darwinNetworkName = "AM-VYH2F56CR6";
      configuration = ./hosts/mac/configuration.nix;
      osIcon = "";
    };
  };
}
