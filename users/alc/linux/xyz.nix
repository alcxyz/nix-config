# users/alc/linux/xyz.nix
{
  config,
  pkgs,
  lib,
  inputs,
  configDir,
  hostRole,
  ...
}: let
  pkgsets = import "${configDir}/modules/shared/pkgsets.nix" {
    inherit pkgs inputs;
  };
  kdeConnectScrollThrottle =
    pkgs.callPackage "${configDir}/modules/nixos/services/kdeconnect-scroll-throttle"
    {};
  gamingWindowMatchers = gamingDesktop.windowMatchers;
  gameWindowGeometryPolicies =
    map (matcher:
      matcher
      // {
        restoreMonitor = "DP-1";
        snapFullHeight = true;
        workspace = 8;
        centerOnRecovery = true;
      })
    gamingWindowMatchers
    ++ map (policy:
      {
        restoreMonitor = "DP-1";
        workspace = 8;
      }
      // policy)
    gamingDesktop.launcherGeometryPolicies;
  gamingDesktop = import ./xyz/gaming/desktop.nix {
    inherit lib xwaylandPrimaryOutput gameWindowGeometryGuard;
  };
  desktopHelpers = import ./xyz/desktop-helpers.nix {
    inherit config lib pkgs gameWindowGeometryPolicies;
  };
  inherit (desktopHelpers) mailWorkspaceScript mailWorkspace closeActiveWindowScript closeActiveWindow xwaylandPrimaryOutput gameWindowGeometryGuard droptermToggle;
  hyprlandContract = import ./xyz/hyprland-contract.nix {
    inherit closeActiveWindowScript config configDir lib mailWorkspaceScript;
  };
in {
  inherit (hyprlandContract) assertions;

  services.restricted-codex-nightly.enable = true;

  # Work Azure sign-in opens in the dedicated Brave Origin profile. The
  # profiles were copied from Brave with new directory names.
  programs.work.bivrost.authenticationBrowser = {
    executable = "brave-origin";
    arguments = ["--profile-directory=Profile 4" "{url}"];
  };

  # Agents read and, with approval, post in Teams chats through a dedicated
  # Chromium instance with its own data directory (teams-chat flake). T3 for
  # this work runs from its own data directory.
  programs.teamsChat = {
    enable = true;
    browser.executable = lib.getExe pkgs.chromium;
    dataDir = "${config.xdg.dataHome}/teams-chat/chromium";
    t3DataDir = "${config.home.homeDirectory}/.t3-bn";
  };

  # Fetches subscription receipts weekly from vendor portals through a
  # dedicated Chromium (portal-receipts flake) and uploads the missing ones to
  # Paperless, with the operator's own Paperless settings. One source instead
  # reads Thunderbird's local mailbox, read-only, for invoices sent as links;
  # it starts Thunderbird on its own workspace when it is not running. All
  # sources are on by default (the flake's sites.<name>.enable). A daily run
  # fetches statements that need a sign-in on the owner's phone, only after the
  # owner confirms in chat through the accounting service (the flake's ADR-0002).
  programs.portalReceipts = {
    enable = true;
    browser.executable = lib.getExe pkgs.chromium;
    # These come from the private operator module; fail at evaluation, not at
    # run time, if it stops setting them.
    paperless = {
      url = config.home.sessionVariables.PAPERLESS_URL or (throw "portal-receipts needs PAPERLESS_URL from the private operator module.");
      tokenFile = config.home.sessionVariables.PAPERLESS_API_TOKEN_FILE or (throw "portal-receipts needs PAPERLESS_API_TOKEN_FILE from the private operator module.");
    };
    bokfor = {
      url = config.home.sessionVariables.BOKFOR_DESK_URL or (throw "portal-receipts needs BOKFOR_DESK_URL from the private operator module.");
      tokenFile = config.home.sessionVariables.BOKFOR_DESK_TOKEN_FILE or (throw "portal-receipts needs BOKFOR_DESK_TOKEN_FILE from the private operator module.");
    };
  };

  # Forwards watched Teams messages to T3 threads with no model in the path. The
  # work flake holds its policy, and its ledger owns the chats and threads. The
  # unit refuses to start until `teams-relay runtime-migrate` has seeded it.
  programs.work.teamsRelay.enable = true;

  # Import the common Linux configuration
  imports = [
    "${configDir}/users/alc/linux/operator.nix"
    "${configDir}/users/alc/workstation-apps.nix"

    "${configDir}/modules/home-manager/programs/wayland-common/default.nix"
    "${configDir}/modules/home-manager/programs/hyprland/default.nix"
    "${configDir}/modules/home-manager/programs/niri/default.nix"
    "${configDir}/modules/home-manager/services/dms/default.nix"
    "${configDir}/modules/home-manager/services/hyprlock/default.nix"
    "${configDir}/modules/home-manager/services/remote-view/default.nix"
    "${configDir}/modules/home-manager/services/waynergy/default.nix"
    "${configDir}/modules/home-manager/programs/foot/default.nix"

    "${configDir}/modules/home-manager/programs/rclone/cloud-sync.nix"

    inputs.work.homeManagerModules.teams-relay
    # Skills that describe secrets come from nix-secrets, beside pandora's.
    inputs.nix-secrets.homeManagerModules.agentSkills
    "${configDir}/modules/home-manager/programs/moonlight-wolf-client/default.nix"
    "${configDir}/modules/home-manager/programs/umu-apps/default.nix"
    "${configDir}/modules/home-manager/programs/stashdb-pop/default.nix"

    "${configDir}/modules/home-manager/services/paperflow/default.nix"
    "${configDir}/modules/home-manager/services/devlog/default.nix"
    # Pushes devlog entries with a deploy key instead of the SSH agent (#805).
    inputs.nix-secrets.homeManagerModules.devlogDeployKey
    # Refreshes a deck report's data from the document portal (xyz only).
    inputs.nix-secrets.homeManagerModules.deckShareReport
    # Refreshes the deck CI runner report from the runner hosts (xyz only).
    inputs.nix-secrets.homeManagerModules.deckRunnerReport
    # Collects subscription usage and checks weekly pace (xyz only).
    inputs.pandora.homeManagerModules.subscriptionReport
    # Refreshes the deck PR review service report from its journal on xps (xyz only).
    inputs.nix-secrets.homeManagerModules.deckReviewReport
    # Refreshes the deck question links page (xyz only).
    inputs.nix-secrets.homeManagerModules.deckQuestionReport
    # Refreshes deck's page of all home services (xyz only).
    inputs.nix-secrets.homeManagerModules.deckServiceReport
    # Refreshes the deck provider cost page (xyz only).
    inputs.nix-secrets.homeManagerModules.deckCostReport
    # Opens a separate browser on a server that exists only while it is used (xyz only).
    inputs.nix-secrets.homeManagerModules.brasilBrowser
    # Ends a timed admin window when its time is up (xyz only).
    inputs.nix-secrets.homeManagerModules.workosProductionWindow
    # Nightly development statistics collector and its private settings.
    inputs.devstats.homeManagerModules.default
    inputs.nix-secrets.homeManagerModules.devstats
    ./xyz/gaming
    gamingDesktop.module
    ./xyz/t3code.nix
    ./xyz/nautilus.nix

    inputs.hyprscratch.homeModules.default
  ];

  # ==================== XYZ-Specific Settings ====================

  services.nixPackagePromotion.dms.enable = true;
  # Neither DMS updates nor Wolf builds run while a game runs (the system's
  # services.gameSignal, ADR-0106); the Wolf build follows the DMS file.
  services.nixPackagePromotion.dms.holdFile = "/run/game-signal/active";
  services.nixPackagePromotion.wolf.enable = true;

  # The ai-stack profile of services.t3code provides t3 and t3code-desktop
  # here; the set's own t3code would only shadow it.
  home.packages =
    lib.remove pkgs.t3code pkgsets.home.${hostRole.homePackageSet}
    ++ [
      closeActiveWindow
      droptermToggle
      mailWorkspace
      pkgs.agent-screen
      pkgs.bokfor
      pkgs.paperweight
      pkgs.paperweight-dev
      pkgs.grove-dev
      pkgs.t3rry
      pkgs.hedgedoc-cli
      pkgs.t3rry-dev
      pkgs.canopy-dev
      pkgs.bivrost-dev
      # Brave Origin replaced regular Brave on xyz (#628).
      pkgs.brave-origin
    ];

  # Agents use a screen of their own in place of this desktop (#1284). No new
  # one starts while a game or a stream runs (services.gameSignal, ADR-0106).
  xdg.configFile."agent-screen/config.json".text = builtins.toJSON {
    busyFile = "/run/game-signal/active";
  };

  # Symlink configs directly to repo checkout for live editing
  xdg.configFile."ncspot/config.toml".source =
    config.lib.file.mkOutOfStoreSymlink "${configDir}/users/alc/configs/ncspot/config.toml";

  # XYZ-specific aliases
  home.shellAliases = {
    pbcopy = "wl-copy";
    pbpaste = "wl-paste";
    # Single-layer remote rebuilds (deploy <host> does both)
    nxsw-nux = "deploy --nixos nux";
    nxsw-nex = "deploy --nixos nex";
    nxsw-rpi0 = "deploy --nixos rpi0";
    nxsw-rpi1 = "deploy --nixos rpi1";
    nxsw-rpi2 = "deploy --nixos rpi2";
    nxsw-rpi3 = "deploy --nixos rpi3";
    hmsw-nux = "deploy --hm nux";
    hmsw-nex = "deploy --hm nex";
    hmsw-rpi0 = "deploy --hm rpi0";
  };

  # Enable XYZ-specific programs
  programs.foot.enable = true;
  programs.hyprland.managed = {
    enable = true;
    manageLegacyConfig = false;
    manageLuaConfig = true;
    liveConfigEditing = false;
    # Match the qualified couch cursor policy. KDE Connect and other absolute
    # pointer paths can be classified as touch input by the compositor, even
    # though they are used as mice inside a windowed Moonlight stream.
    remotePointerInactiveTimeout = 8;
    remotePointerHideOnTouch = false;
    extraLuaFiles = lib.genAttrs ["hyprscratch.lua" "hyprscratch-config.lua"] (
      name: config.xdg.configFile."hypr/${name}".source
    );
    extraLuaConfig = ''
      -- Keep the helper itself cached: it registers its event hooks once.
      package.loaded["hyprscratch-config"] = nil
      require("hyprscratch-config")

      -- The Teams browser for agents opens on its own named workspace
      -- (programs.teamsChat above).
      hl.bind("SUPER + A", hl.dsp.focus({ workspace = "name:teams" }))
      hl.bind("SUPER + SHIFT + A", hl.dsp.window.move({ workspace = "name:teams" }))
      hl.bind("SUPER + ALT + A", hl.dsp.window.move({ workspace = "name:teams", follow = false }))

      -- The receipt browser opens on its own named workspace
      -- (programs.portalReceipts above), where the owner signs in to portals.
      hl.bind("SUPER + R", hl.dsp.focus({ workspace = "name:receipts" }))

      -- The secondary panel is physically 4K even though it runs at 1440p in
      -- this layout. Its useful scrolling widths start at half the output.
      alc_scrolling_column_widths_by_monitor = {
        ["HDMI-A-1"] = { 0.5, 0.666, 1 },
      }

      -- Center the secondary display above the primary ultrawide. Its EDID
      -- omits 1440p, so use a CVT reduced-blanking modeline to keep the iGPU's
      -- compositing load below the native 4K mode. The small logical gap acts
      -- as a soft pointer barrier for the auto-hiding bar.
      hl.monitor({ output = "DP-1", mode = "5120x1440@120", position = "0x1456", scale = 1 })
      hl.monitor({
        output = "HDMI-A-1",
        mode = "modeline 241.50 2560 2608 2640 2720 1440 1443 1448 1481 +hsync -vsync",
        position = "1280x0",
        scale = 1,
      })

      -- Two tiled columns on the 5120x1440 ultrawide must each retain an
      -- exact 2560x1440 content area. Any compositor gap forces Moonlight to
      -- resample its 1440p stream and visibly softens fine detail.
      hl.workspace_rule({
        workspace = "special:special",
        gaps_in = 0,
        gaps_out = 0,
        border_size = 0,
      })
      hl.window_rule({
        name = "shared-special-workspace-opaque",
        match = { workspace = "name:special:special" },
        opacity = "1.0 override 1.0 override 1.0 override",
      })

      -- Keep Moonlight tiled while giving its 2560x1440 stream an exact half
      -- of the ultrawide. Scope this to Moonlight instead of changing the
      -- scrolling layout's one-third default for every other window.
      hl.window_rule({
        name = "moonlight-native-half-width",
        match = { class = "^com.moonlight_stream.Moonlight$" },
        scrolling_width = 0.5,
      })

      ${gamingDesktop.luaRules}

      hl.bind("CTRL + SHIFT + R", hl.dsp.exec_cmd("private-browser-stream"))

      -- Bring the physical displays back after `remote-desk on` without
      -- seeing them, also from the lock screen (ADR-0102).
      hl.bind("SUPER + CTRL + SHIFT + Escape", hl.dsp.exec_cmd("remote-desk off"), { locked = true })
    '';
  };
  programs.niri.managed.enable = true;
  programs.moonlightWolfClient = {
    enable = true;
    videoCodec = "H.264";
    bitrateKbps = 60000;
    public = {
      enable = true;
      videoCodec = "H.264";
      bitrateKbps = 60000;
    };
  };

  programs.hyprscratch = {
    enable = true;
    package = pkgs.hyprscratch;
    settings = {
      daemon = {
        clean = true;
        # The daemon refuses to start without a configuration file, and its
        # default path is not where this immutable session is configured.
        config = "${config.xdg.configHome}/hypr/hyprscratch-config.lua";
      };
      scratchpads.dropterm = {
        title = "dropterm";
        command = "foot -w 2400x1400 --app-id dropterm --title dropterm";
        rules = {
          float = true;
          center = true;
        };
        options.persist = true;
      };
    };
  };

  services.dms.enable = true;
  services.dms.dankSession = {
    enable = true;
    autoStart = true;
  };
  services.dms.settings = {
    audioVisualizerEnabled = false;
    scrollTitleEnabled = false;
    dashOptions.media.waveProgress = false;
  };
  services.dms.idleLock = {
    enable = true;
    command = config.services.hyprlock.lockCommand;
    acMonitorTimeout = 360;
    batteryMonitorTimeout = 0;
    respectExternalInhibitors = true;
  };
  services.dms.pluginSettings.dankAIUsage.enabled = true;
  # What the skills of agents are doing. Its place in the bar is chosen in DMS.
  services.dms.skillMonitor.enable = true;
  services.dms.pluginSettings.dankSkillMonitor.enabled = true;
  # Writes the status of the iPhone and the shared Brave for it.
  programs.ai.skillMonitor.enable = true;
  services.dms.pluginSettings.dankSession = {
    enabled = true;
    # Saving, restoration, frequency, and exclusions are user-owned in the UI.
    # Do not reset them to QA defaults during Home Manager activation.
  };
  services.hyprlock = {
    enable = true;
    turnOffDisplaysOnLock = true;
    displayOffDelay = 360;
  };
  # Reach the live desktop from the Mac through an SSH tunnel (ADR-0102).
  services.remoteView = {
    enable = true;
    output = "DP-1";
    # TigerVNC's picture area when tiled on the Mac's display (2056x1329
    # points, less the menu bar and the window's title bar).
    deskMode = "2056x1262@60";
    physicalOutputs = ["DP-1" "HDMI-A-1"];
  };
  services.waynergy = {
    enable = true;
    screenName = "xyz";
    sourceKeyboard = "mac";
    requireLanAddress = true;
  };
  services.kdeconnect.enable = true;
  # Hyprland's portal does not provide RemoteDesktop. Run KDE Connect through
  # XWayland so phone pointer and keyboard events use XTest instead of evdev;
  # this also keeps them entirely outside Kanata's device-grab path.
  systemd.user.services.kdeconnect.Service = let
    defaults = import "${configDir}/modules/shared/kdeconnect-input.nix";
    hyprlandInput =
      pkgs.callPackage "${configDir}/modules/nixos/services/kdeconnect-hyprland-input"
      {};
  in {
    Type = "dbus";
    BusName = "org.kde.kdeconnect";
    Environment = [
      "QT_QPA_PLATFORM=xcb"
      "KDECONNECT_SCROLL_INTERVAL_MS=${toString defaults.scrollIntervalMs}"
      "KDECONNECT_POINTER_SENSITIVITY=${toString defaults.pointerSensitivity}"
      "KDECONNECT_POINTER_PRECISION_SENSITIVITY=${toString defaults.pointerPrecisionSensitivity}"
      "KDECONNECT_POINTER_ACCELERATION_START=${toString defaults.pointerAccelerationStart}"
      "KDECONNECT_POINTER_ACCELERATION_FULL=${toString defaults.pointerAccelerationFull}"
      "LD_PRELOAD=${hyprlandInput}/lib/libkdeconnect-hypr-pointer-shim.so"
    ];
    Restart = lib.mkForce "on-failure";
  };
  systemd.user.services.kdeconnect-hypr-pointer = let
    hyprlandInput =
      pkgs.callPackage "${configDir}/modules/nixos/services/kdeconnect-hyprland-input"
      {};
  in {
    Unit = {
      Description = "KDE Connect Hyprland pointer bridge";
    };
    Service = {
      ExecStart = lib.getExe hyprlandInput;
      Restart = "always";
      RestartSec = 1;
    };
    Install.WantedBy = ["default.target"];
  };
  # The package's stock D-Bus service starts a second unmanaged daemon. Route
  # activation to the supervised XWayland unit instead.
  xdg.dataFile."dbus-1/services/org.kde.kdeconnect.service".text = ''
    [D-BUS Service]
    Name=org.kde.kdeconnect
    Exec=${pkgs.systemd}/bin/systemctl --user start kdeconnect.service
    SystemdService=kdeconnect.service
  '';
  services.udiskie = {
    enable = true;
    tray = "never";
  };
  systemd.user.services.udiskie = {
    Unit = {
      After = lib.mkForce [];
      PartOf = lib.mkForce [];
    };
    Install.WantedBy = lib.mkForce ["default.target"];
  };

  services.devlog.enable = true;
  services.devlog.weekly.enable = true;
  services.devlog.forgejo.url = "https://git.alc.xyz";
  # Agents push and open PRs and issues as these accounts.
  services.devlog.forgejo.extraUsers = ["hugin"];
  services.devlog.github.app = "alcxyz-hugin";
  services.devlog.repoUrl = "git@git-ssh.alc.xyz:alcxyz/devlog.git";
  services.devstats.enable = true;

  # Browser and mail caches fill the system pool; rootless Podman images are
  # pruned too (xyz only).
  services.home-cache-trim = {
    enable = true;
    cacheDirectories = ["BraveSoftware" "zen" "net.imput.helium" "mozilla" "vivaldi" "thunderbird"];
    maxAgeDays = 30;
    podmanImageMaxAgeDays = 30;
  };

  # Agents start hundreds of dev shells a day, and /tmp is on the system pool.
  services.nix-shell-temp-trim = {
    enable = true;
    claudeSessionMaxAgeDays = 14;
  };

  # The deck app beside T3: it reports the threads to the service that shows them
  # and relays credential approvals. Those pages are reached through this host's
  # oauth2-proxy, which admits the Pocket ID admins group; deck checks the
  # forwarded ID token itself as well.
  services.agent-dashboard = {
    enable = true;
    # The agent roles report, refreshed hourly (pandora ADR-0006).
    roleReport.enable = true;
    settings = {
      listen = "0.0.0.0:3775";
      publicOrigin = "https://approve.deck.alc.xyz";
      auth = {
        issuer = "https://id.alc.xyz";
        clientID = "deck";
        group = "admins";
      };
      # Summaries are reasoning the owner acts on, so they use the standard role
      # (nix-packages ADR-0012).
      threads.summaryRole = "standard";
      # Credential approvals with a pinned passkey (nix-packages ADR-0018). The
      # spool is the helper's default for this user.
      consent.spoolDir = "/run/user/1000/credential-consent";
      threads.instance = [
        {
          name = "main";
          label = "xyz";
          db = "${config.home.homeDirectory}/.t3/userdata/statev2.sqlite";
          webURL = "https://t3code.alc.xyz";
        }
      ];
    };
  };

  programs.ai.enable = true;
  programs.ai.forgejoMcp.enable = true;
  programs.ai.prReview.selftest.enable = true;
  programs.stashdb-pop.enable = true;

  services.cloud-sync = {
    enable = true;
    syncInterval = "15m";

    googleDrive = {
      enable = true;
      remote = "gdrive";
      localPath = "${config.home.homeDirectory}/Cloud/GoogleDrive";
    };

    dropbox = {
      enable = true;
      remote = "dropbox";
      localPath = "${config.home.homeDirectory}/Cloud/Dropbox";
    };

    # One-way mirror of the Madideal account's whole drive (#1087): local
    # changes under localPath are overwritten or deleted by the next sync.
    oneDrive = {
      enable = true;
      remote = "onedrive-madideal";
      localPath = "${config.home.homeDirectory}/Cloud/OneDriveMadideal";
      # The Personal Vault ("Cofre Pessoal" in Portuguese) cannot be listed
      # while locked.
      exclude = ["/Cofre Pessoal/**"];
    };
  };
}
