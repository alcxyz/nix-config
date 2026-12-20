{
  inputs,
  nixpkgs,
  nix-packages,
  supportedSystems,
}: let
  lib = nixpkgs.lib;
in
  lib.genAttrs supportedSystems (
    system: let
      overlays = [
        (import ./overlays/cacert-blacklist.nix {inherit lib;})
        (
          _final: _prev: let
            np = nix-packages.packages.${system};
            wanted = [
              "forge-mirror"
              "gh-app"
              "git-identity-guard"
              "ndrop"
              "zfs-auto-unlock"
              "openzfs_7_3"
              "ghostty"
              "kdash"
              "t3code"
              "ai-stack-upstream"
              "claude-code"
              "codex-app-server"
              "codex-cli"
              "credential-approval"
              "deck"
              "desk"
              "devlog"
              "omniwm"
              "zen-browser"
              "nix-deploy"
              "k8s-node-reboot"
              "nix-gc-maintenance"
              "revkit"
              "workspace-sync"
              "workmux"
            ];
            pt = inputs.paperless-tools.packages.${system} or {};
            regnskap = inputs.regnskap.packages.${system} or {};
            ptDev = inputs.paperless-tools-dev.packages.${system} or {};
            regnskapDev = inputs.regnskap-dev.packages.${system} or {};
            bivrost = inputs.bivrost.packages.${system} or {};
            bivrostDev = inputs.bivrost-dev.packages.${system} or {};
            groveDev = inputs.grove-dev.packages.${system} or {};
            canopyDev = inputs.canopy-dev.packages.${system} or {};
            stashdb-pop = inputs.stashdb-pop.packages.${system} or {};
            hyprscratch = inputs.hyprscratch.packages.${system} or {};
            hedgedoc = inputs.hedgedoc.packages.${system} or {};
            t3rry = inputs.t3rry.packages.${system} or {};
            t3rryDev = inputs.t3rry-dev.packages.${system} or {};
            vidown = inputs.vidown.packages.${system} or {};
            lacksAwsLc = pkg: !(builtins.any (p: (p.pname or "") == "aws-lc") (pkg.buildInputs or []));
          in
            (lib.filterAttrs (n: _: builtins.elem n wanted) np)
            // (lib.filterAttrs (
                n: _:
                  builtins.elem n [
                    "paperweight"
                  ]
              )
              pt)
            // lib.optionalAttrs (bivrost ? default) {
              bivrost = bivrost.default;
            }
            // lib.optionalAttrs (vidown ? default) {
              vidown = vidown.default;
            }
            # nixpkgs' hedgedoc is the server; this is the posting CLI.
            // lib.optionalAttrs (hedgedoc ? default) {
              hedgedoc-cli = hedgedoc.default;
            }
            // lib.optionalAttrs (regnskap ? bokfor) {
              inherit (regnskap) bokfor;
            }
            # Dev builds keep their own command name and paperweight state
            # (ADR-0087). paperweight reads XDG_STATE_HOME only for its reports
            # and does not pass it to the LLM CLIs. bokfor-dev is run by the
            # nix-secrets launcher.
            // lib.optionalAttrs (ptDev ? paperweight) {
              paperweight-dev = _prev.writeShellScriptBin "paperweight-dev" ''
                export XDG_STATE_HOME="''${XDG_STATE_HOME:-$HOME/.local/state}/paperweight-dev"
                exec ${ptDev.paperweight}/bin/paperweight "$@"
              '';
            }
            // lib.optionalAttrs (regnskapDev ? bokfor) {
              bokfor-dev = regnskapDev.bokfor;
            }
            # App dev builds only take a -dev command name (ADR-0089). They share
            # the release's config, cache and log, because changing XDG paths
            # would also move the state of the editors and git tools they open.
            // lib.optionalAttrs (groveDev ? default) {
              grove-dev = _prev.writeShellScriptBin "grove-dev" ''
                exec ${groveDev.default}/bin/grove "$@"
              '';
            }
            // lib.optionalAttrs (bivrostDev ? default) {
              bivrost-dev = _prev.writeShellScriptBin "bivrost-dev" ''
                exec ${bivrostDev.default}/bin/bivrost "$@"
              '';
            }
            // lib.optionalAttrs (canopyDev ? default) {
              canopy-dev = _prev.writeShellScriptBin "canopy-dev" ''
                exec ${canopyDev.default}/bin/canopy "$@"
              '';
            }
            // lib.optionalAttrs (stashdb-pop ? default) {
              stashdb-pop = stashdb-pop.default;
            }
            # The Home Manager module comes from the same input, so a flake
            # update moves both together. Hyprland 0.57 identifies workspaces
            # by address; upstream compares names, which breaks workspaces with
            # a default_name. A failing patch means upstream changed this code.
            // lib.optionalAttrs (hyprscratch ? default) {
              hyprscratch = hyprscratch.default.overrideAttrs (old: {
                patches = (old.patches or []) ++ [./overlays/hyprscratch-workspace-address.patch];
              });
            }
            // lib.optionalAttrs (t3rry ? default) {
              t3rry = t3rry.default;
            }
            // lib.optionalAttrs (t3rryDev ? default) {
              t3rry-dev = _prev.writeShellScriptBin "t3rry-dev" ''
                exec ${t3rryDev.default}/bin/t3rry "$@"
              '';
            }
            // {
              k3s-flannel-node-source = _prev.callPackage "${nix-packages}/pkgs/k3s-flannel-node-source" {};
              nix-deploy = _prev.callPackage ../packages/nix-deploy {
                nixDeploy = np.nix-deploy;
              };
              reportcraft = inputs.reportcraft.packages.${system}.default;
              nixbox-plymouth-theme = _prev.callPackage ../packages/nixbox-plymouth-theme {};
              nixbox-session-splash = _prev.callPackage ../packages/nixbox-session-splash {
                inherit (_final) quickshell;
              };
              # The pinned downstream FFmpeg 8.1 source needs the previous
              # dependency set, notably OpenAPV's pre-1.1 API (issue #787).
              ffmpeg-v4l2-request = inputs.nixpkgs-azure-cli.legacyPackages.${system}.callPackage ../packages/ffmpeg-v4l2-request {};
              moonlight-v4l2-request = _prev.moonlight-qt.override {
                ffmpeg = _final.ffmpeg-v4l2-request;
              };
              # Keep the Pi 3 client as its own derivation so board-specific
              # Moonlight/FFmpeg fixes can evolve independently of rpi0.
              # Stay on the previous package set's Moonlight 6.1.0, the release
              # the Qt DRM master patch was qualified on: 6.2.0 drops DRM master
              # after its plane test, which would take it from Qt EGLFS.
              moonlight-rpi3 = inputs.nixpkgs-azure-cli.legacyPackages.${system}.moonlight-qt.overrideAttrs (old: {
                pname = "moonlight-rpi3";
                patches =
                  (old.patches or [])
                  ++ [
                    ../packages/moonlight-rpi3/use-qt-drm-master.patch
                    ../packages/moonlight-rpi3/log-periodic-video-stats.patch
                  ];
                qmakeFlags = (old.qmakeFlags or []) ++ ["CONFIG+=gpuslow"];
              });
              # pihole-ftl 6.7.1 sets but never reads a variable in
              # src/config/validator.c, which GCC 16 promotes to an error.
              pihole-ftl = _prev.pihole-ftl.overrideAttrs (old: {
                env =
                  (old.env or {})
                  // {
                    NIX_CFLAGS_COMPILE = toString [
                      (old.env.NIX_CFLAGS_COMPILE or "")
                      "-Wno-error=unused-but-set-variable"
                    ];
                  };
              });
              # nixpkgs' cargoSetupHook now sets AWS_LC_SYS_USE_SYSTEM=1, so
              # aws-lc-sys needs aws-lc as a build input (NixOS/nixpkgs#585124).
              # Upstream added it to codex (#584667, with the other forced
              # system libraries) and ncspot (#585208). Applies only while
              # nixpkgs' package lacks aws-lc, so it ends by itself; then
              # remove it.
              codex =
                if lacksAwsLc _prev.codex
                then
                  _prev.codex.overrideAttrs (old: {
                    buildInputs = old.buildInputs ++ [_prev.aws-lc _prev.oniguruma _prev.sqlite _prev.zstd];
                  })
                else _prev.codex;
              ncspot =
                if lacksAwsLc _prev.ncspot
                then
                  _prev.ncspot.overrideAttrs (old: {
                    buildInputs = old.buildInputs ++ [_prev.aws-lc];
                  })
                else _prev.ncspot;
            }
            # Raspberry Pi kernels omit modules that the generic NixOS module
            # closure expects. Apply nixos-hardware's allow-missing workaround
            # here because NixOS receives this package set as read-only.
            // lib.optionalAttrs (system == "aarch64-linux") {
              makeModulesClosure = args:
                _prev.makeModulesClosure (args // {allowMissing = true;});
            }
            // lib.optionalAttrs _prev.stdenv.hostPlatform.isLinux {
              # The one quickshell for DMS, xps's DMS unit and the session
              # splash: the upstream git build, since every variant is its own
              # C++ build.
              quickshell = inputs.quickshell.packages.${system}.default;
              # nixpkgs set opencode 2.2.5's node_modules hash under bun 1.4.2;
              # bun 1.4.4 filters optional dependencies by libc, so Linux gets
              # another tree. Applies only while nixpkgs keeps the broken hash,
              # so it ends by itself; then remove it.
              # https://github.com/NixOS/nixpkgs/issues/582673
              opencode =
                if (_prev.opencode.node_modules.outputHash or null) == "sha256-xfOVcw1+waLVNhFDwzOtzxrUSQEogvn88YomydOlhwc="
                then
                  _prev.opencode.overrideAttrs (old: {
                    node_modules = old.node_modules.overrideAttrs {
                      outputHash = "sha256-prx9dX7kUvs/E3zopkaPk5LXh3xJAy5sZeum/W8L7cA=";
                    };
                  })
                else _prev.opencode;
            }
        )
        # Last, so a pin wins over the overlays above (ADR-0110).
        (import ./overlays/pins.nix {
          inherit lib inputs system;
          pins = import ./pins.nix;
        })
      ];
    in
      import nixpkgs {
        inherit system overlays;
        config = {
          allowUnfree = true;
          allowUnsupportedSystem = true;
          # Required by bitwarden-desktop 2026.5.0 until nixpkgs moves it off electron_39.
          permittedInsecurePackages = lib.optionals (system == "x86_64-linux") [
            "electron-39.8.10"
          ];
        };
      }
  )
