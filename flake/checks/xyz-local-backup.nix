{
  lib,
  pkgs,
}:
if !pkgs.stdenv.hostPlatform.isLinux
then pkgs.runCommand "xyz-local-backup-linux-only" {} ''touch "$out"''
else let
  script = localBackup: let
    policy =
      (lib.evalModules {
        modules = [
          ../../hosts/xyz/storage-policy-options.nix
          {
            xyz.storage.policy = {
              runtime = {
                pool = "fixture-runtime";
                datasets = {
                  docker = "fixture-runtime/docker";
                  steam-headless = "fixture-runtime/steam";
                };
                retiredK3sDataset = "fixture-runtime/retired";
              };
              appState.datasets = lib.genAttrs ["calibre" "calibre-web" "plex" "qbittorrent" "stash"] (name: "fixture-appstate/${name}");
              localBackup =
                {
                  pool = "fixture-backup";
                  lockLabel = "fixture";
                  appStateRoot = "fixture-backup/appstate";
                  appStateSchedule = "daily";
                  replicateK8s = false;
                }
                // localBackup;
              games = {
                pool = "fixture-games";
                dataset = "fixture-games/data";
                mountpoint = "/var/lib/fixture-games";
              };
            };
          }
        ];
      }).config;
    storage = import ../../hosts/xyz/storage.nix {
      inherit lib pkgs;
      config =
        policy
        // {
          boot.zfs.package = pkgs.zfs;
          services.forgejo-actions-runner = {
            enable = false;
            isolatedDocker.enable = false;
          };
        };
    };
    package =
      lib.findFirst (package: lib.getName package == "xyz-local-backup")
      (throw "xyz-local-backup is not installed")
      storage.config.environment.systemPackages;
  in
    pkgs.writeText "xyz-local-backup-fixture.sh" (builtins.unsafeDiscardStringContext package.text);
  withRetention = daily: weekly: monthly: script {appStateRetention = {inherit daily weekly monthly;};};
in
  pkgs.runCommand "xyz-local-backup-contract" {
    nativeBuildInputs = [pkgs.bash pkgs.coreutils pkgs.python3 pkgs.util-linux];
  } ''
    timeout -k 5 180 python3 ${./test-xyz-local-backup.py} \
      ${script {}} \
      ${withRetention 7 4 3} \
      ${withRetention 1 0 0}
    touch "$out"
  ''
