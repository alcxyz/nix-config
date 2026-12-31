# The home backup on real ZFS datasets: one mounted below the home is in the
# backup at its place, and the paths and the retention of the backup stay the same.
{pkgs}:
pkgs.testers.runNixOSTest {
  name = "snapshot-restic-home";
  node.pkgs = pkgs.lib.mkForce pkgs;
  nodes.machine = {lib, ...}: {
    imports = [
      ../../modules/nixos/hardware/zfs-latest-kernel.nix
      ../../modules/nixos/services/snapshot-restic-home
    ];
    system.stateVersion = "26.05";
    networking.hostId = "deadbeef";
    virtualisation.memorySize = 2048;
    environment.systemPackages = [pkgs.restic];
    services.snapshot-restic-home = {
      enable = true;
      sourceDataset = "tank/home";
      sourceRelativePath = "user";
      repositoryDataset = "backup/restic";
      repositoryMountPoint = "/backup/restic";
      repositoryQuota = "200M";
      passwordFile = "/etc/restic-password";
      excludePatterns = ["/app/cache"];
    };
    environment.etc."restic-password".text = "test";
    specialisation.nested.configuration.services.snapshot-restic-home.nestedDatasets.app = "tank/app";
    # The test creates the pools, so nothing starts the backup by itself.
    systemd.timers.xyz-home-backup.enable = lib.mkForce false;
  };
  testScript = ''
    import json

    source = "/run/snapshot-restic-home/source"
    env = "RESTIC_REPOSITORY=/backup/restic/repository RESTIC_PASSWORD_FILE=/etc/restic-password"

    def files():
        return machine.succeed(f"{env} restic ls latest --quiet").splitlines()

    def backup():
        machine.succeed("systemctl start xyz-home-backup.service")
        assert machine.succeed("zfs list -H -t snapshot -o name").strip() == ""
        machine.fail(f"mountpoint -q {source}")

    machine.start()
    machine.wait_for_unit("multi-user.target")
    machine.succeed(
        "modprobe zfs",
        "truncate -s 512M /var/lib/tank.img /var/lib/backup.img",
        "zpool create -O mountpoint=none tank /var/lib/tank.img",
        "zfs create -o mountpoint=legacy tank/home",
        "mount -t zfs tank/home /home",
        "head -c 32 /dev/urandom > /var/lib/key",
        "zpool create -O encryption=on -O keyformat=raw -O keylocation=file:///var/lib/key -O mountpoint=none backup /var/lib/backup.img",
        "mkdir -p /home/user/app/cache",
        "echo old > /home/user/app/data",
        "echo home > /home/user/file",
        "echo x > /home/user/app/cache/junk",
    )

    with subtest("without nested datasets"):
        backup()
        listed = files()
        assert f"{source}/app/data" in listed and f"{source}/file" in listed, listed
        assert f"{source}/app/cache/junk" not in listed, listed

    machine.succeed("/run/booted-system/specialisation/nested/bin/switch-to-configuration test")

    with subtest("a nested dataset is backed up at its place"):
        machine.succeed(
            "zfs create -o mountpoint=legacy tank/app",
            "mv /home/user/app /home/user/app-old",
            "mkdir /home/user/app",
            "mount -t zfs tank/app /home/user/app",
            "cp -a /home/user/app-old/. /home/user/app/",
            "rm -r /home/user/app-old",
            "echo new > /home/user/app/data",
        )
        backup()
        listed = files()
        assert f"{source}/app/data" in listed and f"{source}/file" in listed, listed
        assert f"{source}/app/cache/junk" not in listed, listed
        assert machine.succeed(f"{env} restic dump latest {source}/app/data").strip() == "new"

    def incomplete(text):
        machine.succeed(f"echo {text} > /home/user/file")
        machine.fail("systemctl start xyz-home-backup.service")
        assert machine.succeed("zfs list -H -t snapshot -o name").strip() == ""
        machine.fail(f"mountpoint -q {source}")
        assert machine.succeed(f"{env} restic dump --tag home-incomplete latest {source}/file").strip() == text
        # The complete backup of the same day is still there.
        assert machine.succeed(f"{env} restic dump --tag home latest {source}/app/data").strip() == "new"

    with subtest("without its nested dataset the rest is backed up apart, and the service fails"):
        # Something may have written to the empty place meanwhile.
        machine.succeed("umount /home/user/app", "echo stray > /home/user/app/data")
        incomplete("unmounted")
        machine.succeed("systemctl start snapshot-restic-home-maintenance.service")
        assert machine.succeed(f"{env} restic dump --tag home latest {source}/app/data").strip() == "new"

    with subtest("a symlink on the way does not put the snapshot over the live files"):
        machine.succeed(
            "rm -r /home/user/app",
            "mkdir /home/elsewhere",
            "ln -s /home/elsewhere /home/user/app",
            "mount -t zfs tank/app /home/user/app",
        )
        incomplete("symlink")
        machine.succeed("echo live > /home/elsewhere/live && rm /home/elsewhere/live")
        machine.succeed(
            "umount /home/elsewhere",
            "rm /home/user/app",
            "mkdir /home/user/app",
            "mount -t zfs tank/app /home/user/app",
        )

    with subtest("the retention counts all backups together"):
        # restic forget groups by host and paths.
        snapshots = json.loads(machine.succeed(f"{env} restic snapshots --tag home --json"))
        assert len(snapshots) > 1 and all(s["paths"] == [source] for s in snapshots), snapshots

    with subtest("leftovers of a killed run are cleared from both datasets"):
        machine.succeed(
            "zfs snapshot -o snapshot-restic-home:temporary=true tank/home@restic-20260101T000000Z-1 tank/app@restic-20260101T000000Z-1",
            f"mount --bind /home/.zfs/snapshot/restic-20260101T000000Z-1/user {source}",
            f"mount --bind /home/user/app/.zfs/snapshot/restic-20260101T000000Z-1 {source}/app",
        )
        backup()
  '';
}
