# hosts/mac/configuration.nix
{
  config,
  pkgs,
  lib,
  inputs,
  configDir,
  accountUsername,
  accountHomeDirectory,
  hostInventory,
  ...
}: let
  pkgsets = import "${configDir}/modules/nixos/common/pkgsets.nix" {
    inherit pkgs inputs;
  };
  networkName = hostInventory.darwinNetworkName or "mac";
  macSshOn = pkgs.writeShellScriptBin "mac-ssh-on" ''
    set -euo pipefail

    service="system/com.openssh.sshd"
    plist="/System/Library/LaunchDaemons/ssh.plist"

    if [ "$(id -u)" -ne 0 ]; then
      exec sudo -- "$0" "$@"
    fi

    echo "enabling macOS Remote Login..." >&2
    /bin/launchctl enable "$service"

    if ! /bin/launchctl print "$service" >/dev/null 2>&1; then
      /bin/launchctl bootstrap system "$plist"
    fi

    if /usr/bin/nc -G 3 -z 127.0.0.1 22 >/dev/null 2>&1; then
      echo "Remote Login is listening on port 22."
    else
      echo "Remote Login did not start; a management policy may be blocking it." >&2
      exit 1
    fi
  '';
  xyzLanAddress = "192.168.1.10";
  shellPackages = {
    bash = pkgs.bashInteractive;
    zsh = pkgs.zsh;
  };
  # Five generations per profile, as on xps: the store shares its APFS
  # container with the rest of the disk (ADR-0013).
  nixGenerationRetention = pkgs.writeShellScript "nix-generation-retention" ''
    export SUDO_BIN=/usr/bin/sudo
    exec ${lib.getExe pkgs.nix-gc-maintenance} \
      --automatic-retention \
      --keep 5 \
      --user ${lib.escapeShellArg accountUsername} \
      --home ${lib.escapeShellArg accountHomeDirectory}
  '';

  # Define common trackpad settings using actual plist key names
  customTrackpadSettings = {
    # --- General ---
    Clicking = true; # Tap to click
    TrackpadRightClick = true; # Secondary click (e.g., two-finger click)

    # --- Scroll & Zoom ---
    TrackpadMomentumScroll = true; # Smooth scrolling
    TrackpadPinch = true; # Pinch to zoom
    TrackpadRotate = true; # Rotate gesture

    # --- Page Navigation ---
    # Two-finger swipe left/right to navigate pages
    TrackpadScrollToNextOrPreviousPageGesture = true;

    # --- Multi-Finger Swipes ---
    # Three-finger horizontal swipe: Swipe between full-screen apps
    TrackpadThreeFingerHorizSwipeGesture = 2;
    # Three-finger vertical swipe: Mission Control (up) & App Exposé (down)
    TrackpadThreeFingerVertSwipeGesture = 2;

    # --- Three Finger Drag ---
    # Disable Three Finger Drag to allow three-finger swipes to work
    TrackpadThreeFingerDrag = false;
    # Enable standard click-and-drag (press, hold, move)
    TrackpadDragging = true;

    # --- Other Tap Gestures (Examples) ---
    # TrackpadThreeFingerTapGesture = 2; # Look up & data detectors
    # TrackpadFourFingerTapGesture = 0; # Off
  };
in {
  imports = [
    "${configDir}/modules/shared/shell.nix"
  ];

  # ============================================================================
  # Nix Configuration
  # ============================================================================
  # ... (rest of your Nix configuration remains the same) ...
  nix = {
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      keep-derivations = true;
      keep-outputs = true;
      # Emergency backstop: when free space drops below min-free during a
      # build or substitution, Nix collects dead paths until max-free is
      # available. Like scheduled GC, it never deletes generations (ADR-0013).
      min-free = 10 * 1024 * 1024 * 1024;
      max-free = 50 * 1024 * 1024 * 1024;
      trusted-users = [
        "root"
        "@admin"
      ];

      substituters = [
        "https://cache.nixos.org/"
        "https://nix-community.cachix.org"
      ];
      trusted-public-keys = [
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
        "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      ];
    };

    linux-builder = {
      enable = true;
      speedFactor = 3;
      # PAW builds arm64 workspace images here: T3 and provider runtimes
      # plus a ~1.7 GB image compression, which the 1 CPU / 3 GB default
      # cannot do in reasonable time. The host has 12 cores and 36 GB.
      maxJobs = 4;
      config = {lib, ...}: {
        # The nix-builder profile pins these without a priority.
        virtualisation.cores = lib.mkForce 6;
        virtualisation.memorySize = lib.mkForce 12288;
        virtualisation.diskSize = lib.mkForce (60 * 1024);
      };
    };

    gc = {
      automatic = true;
      # Collects every dead path, uncapped, and never deletes generations.
      # Guarded generation retention runs separately shortly before this
      # job; see ADR-0013.
      interval = {
        Hour = 2;
        Minute = 0;
      };
    };

    optimise = {
      automatic = true;
      interval = {
        Weekday = 0;
        Hour = 3;
        Minute = 0;
      };
    };
  };

  # launchd has no direct dependency edge between calendar jobs. Run guarded
  # retention shortly before the daily GC; the retention command only
  # manages verified roots, while nix-gc collects dead store paths.
  launchd.daemons.nix-generation-retention.serviceConfig = {
    ProgramArguments = ["${nixGenerationRetention}"];
    StartCalendarInterval = {
      Hour = 1;
      Minute = 45;
    };
    RunAtLoad = false;
    ProcessType = "Background";
    LowPriorityIO = true;
    Nice = 10;
  };

  # ============================================================================
  # System Information
  # ============================================================================
  networking = {
    hostName = networkName;
    computerName = networkName;
    localHostName = networkName;
  };

  system.activationScripts.networking.text = lib.mkAfter ''
    echo "configuring k8s api local host alias..." >&2
    hosts_file=/etc/hosts
    tmp_file="$(mktemp /tmp/nix-darwin-hosts.XXXXXX)"

    awk '
      /^# nix-config k8s-api.local begin$/ { skip = 1; next }
      /^# nix-config k8s-api.local end$/ { skip = 0; next }
      skip != 1 { print }
    ' "$hosts_file" > "$tmp_file"

    {
      printf '\n# nix-config k8s-api.local begin\n'
      printf '192.168.1.250 k8s-api.local\n'
      printf '# nix-config k8s-api.local end\n'
    } >> "$tmp_file"

    chown root:wheel "$tmp_file"
    chmod 0644 "$tmp_file"
    mv "$tmp_file" "$hosts_file"

    echo "configuring xyz nfs mounts..." >&2

    if [ ! -d /Volumes/stash ]; then
      install -d -m 0755 /Volumes/stash
    fi

    fstab_file=/etc/fstab
    tmp_file="$(mktemp /tmp/nix-darwin-fstab.XXXXXX)"

    if [ -f "$fstab_file" ]; then
      awk '
        /^# nix-config xyz nfs begin$/ { skip = 1; next }
        /^# nix-config xyz nfs end$/ { skip = 0; next }
        skip != 1 { print }
      ' "$fstab_file" > "$tmp_file"
    else
      : > "$tmp_file"
    fi

    {
      printf '\n# nix-config xyz nfs begin\n'
      printf '${xyzLanAddress}:/tank/stash /Volumes/stash nfs rw,vers=4,tcp,resvport 0 0\n'
      printf '# nix-config xyz nfs end\n'
    } >> "$tmp_file"

    if [ -f "$fstab_file" ] \
      && grep -Fqx '# nix-config xyz nfs begin' "$fstab_file" \
      && grep -Fqx '${xyzLanAddress}:/tank/stash /Volumes/stash nfs rw,vers=4,tcp,resvport 0 0' "$fstab_file" \
      && grep -Fqx '# nix-config xyz nfs end' "$fstab_file"; then
      rm -f "$tmp_file"
    else
      chown root:wheel "$tmp_file"
      chmod 0644 "$tmp_file"
      mv "$tmp_file" "$fstab_file"
    fi

    if [ -x /usr/sbin/automount ]; then
      /usr/sbin/automount -vc >/dev/null || true
    fi
  '';

  services.openssh.enable = true;

  # Keyboard remapping: Karabiner Elements (brew cask), config managed
  # declaratively via home-manager — see ADR-0011.

  time.timeZone = "Europe/Oslo";

  # ============================================================================
  # Primary User (Required for system defaults)
  # ============================================================================
  system.primaryUser = accountUsername;

  users.users.${accountUsername} = {
    home = accountHomeDirectory;
    shell = shellPackages.${config.alc.shell.default};
  };

  # ============================================================================
  # System Packages
  # ============================================================================
  environment = {
    systemPackages =
      pkgsets.system.mac
      ++ [
        macSshOn
      ];
    shells = with pkgs; [
      bash
      zsh
    ];
    variables = {
      EDITOR = "nvim";
    };
  };

  # Homebrew supplies macOS tools and native integrations such as Podman's VM.
  homebrew = {
    enable = true;
    taps = [
      "netbirdio/tap"
    ];
    brews = [
      "libfido2"
      "netbirdio/tap/netbird"
      "openssh"
      "podman"
      "synergy-core"
    ];
    casks = [
      "audacity"
      "brave-browser"
      "codexbar"
      "docker-desktop"
      "dropbox"
      "etcher"
      "ghostty"
      "iterm2"
      "karabiner-elements"
      "keyman"
      "ledger-wallet"
      "microsoft-teams"
      "moonlight"
      # The native cask also owns NetBird's launchd service installation.
      "netbirdio/tap/netbird-ui"
      "obs"
      "obsidian"
      "omniwm"
      "freelens"
      {
        # Where the existing copy lives, so Homebrew adopts it.
        name = "steam";
        args.appdir = "~/Applications";
      }
      "t3-code@nightly"
      "thunderbird"
      # Viewer for xyz's remote view, reached through desk (ADR-0102).
      "tigervnc"
      "tinycast"
      "upscayl"
      "vorssaint"
      "wezterm"
      "wispr-flow"
      "zen"
    ];
    onActivation = {
      autoUpdate = true;
      upgrade = true;
      # Uninstall whatever Homebrew has that is not declared here (ADR-0073).
      cleanup = "uninstall";
    };
  };

  # ============================================================================
  # Programs
  # ============================================================================
  programs = {
    zsh.enable = true;

    gnupg.agent = {
      enable = true;
      enableSSHSupport = true;
    };
  };

  # ============================================================================
  # System Defaults
  # ============================================================================
  system.defaults = {
    NSGlobalDomain = {
      AppleInterfaceStyle = "Dark";
      AppleShowAllExtensions = true;
      AppleICUForce24HourTime = true;
      KeyRepeat = 2;
      InitialKeyRepeat = 15;
      PMPrintingExpandedStateForPrint = true;
      PMPrintingExpandedStateForPrint2 = true;
      "com.apple.swipescrolldirection" = true; # Natural scrolling
    };

    finder = {
      AppleShowAllExtensions = true;
      AppleShowAllFiles = true;
      CreateDesktop = false;
      ShowPathbar = true;
      ShowStatusBar = true;
      _FXShowPosixPathInTitle = true;
      _FXSortFoldersFirst = true;
      FXDefaultSearchScope = "SCcf";
      FXEnableExtensionChangeWarning = false;
      # Consider moving FXDesktop... settings from CustomUserPreferences here for consolidation
    };

    dock = {
      autohide = true;
      autohide-delay = 0.0;
      autohide-time-modifier = 0.2;
      expose-animation-duration = 0.1;
      launchanim = false;
      magnification = true;
      minimize-to-application = true;
      mineffect = "scale";
      orientation = "bottom";
      show-process-indicators = true;
      show-recents = false;
      static-only = true;
      tilesize = 44;
    };

    spaces = {
      # Required by Paneru. In the underlying plist, false means macOS
      # "Displays have separate Spaces" is enabled. Requires logout/login.
      spans-displays = false;
    };

    # We will NOT use the `system.defaults.trackpad` alias here to avoid key name mismatches.
    # Instead, we'll set all trackpad preferences via CustomUserPreferences below,
    # using the actual plist key names defined in `customTrackpadSettings`.
    # Your original minimal trackpad settings were:
    # trackpad = {
    #   Clicking = true;
    #   TrackpadThreeFingerDrag = true;
    # };
    # These keys ARE valid for the alias, but our `customTrackpadSettings` is more comprehensive
    # and includes keys not directly aliased or aliased with different names.

    screencapture = {
      disable-shadow = true;
      location = "${accountHomeDirectory}/Pictures/Screenshots";
      type = "png";
    };

    ActivityMonitor = {
      IconType = 2;
      SortColumn = "CPUUsage";
      SortDirection = 0;
    };

    menuExtraClock = {
      Show24Hour = true;
      ShowSeconds = true;
    };

    loginwindow = {
      GuestEnabled = false;
      SHOWFULLNAME = true;
      LoginwindowText = "Those who would give up essential Liberty, to purchase a little temporary Safety, deserve neither Liberty nor Safety.";
    };

    screensaver = {
      askForPasswordDelay = 10;
    };

    CustomUserPreferences = {
      # Your existing Safari preferences (if you uncomment them)
      /*
      "com.apple.Safari" = {
        AutoOpenSafeDownloads = false;
        IncludeDevelopMenu = true;
        ShowFullURLInSmartSearchField = true;
        WebKitDeveloperExtrasEnabledPreferenceKey = true;
      };
      */

      # Restore Spotlight's default Cmd+Space shortcut, which was disabled for
      # Raycast. Parameters are (character, key code, modifier mask) for Space.
      "com.apple.symbolichotkeys" = {
        AppleSymbolicHotKeys = {
          # 64 = Spotlight search (Cmd+Space)
          "64" = {
            enabled = true;
            value = {
              parameters = [32 49 1048576];
              type = "standard";
            };
          };
          # 65 = Finder search window (Cmd+Option+Space). Karabiner's
          # Option+Space WezTerm toggle accepts any extra modifier and owns it.
          "65" = {
            enabled = false;
          };
        };
      };

      ".GlobalPreferences" = {
        NSUserKeyEquivalents = {
          "Hide Others" = "";
          "Minimize All" = "";
        };
      };

      "com.t3tools.t3code" = {
        NSUserKeyEquivalents = {
          "Hide Others" = "";
          "Hide T3 Code (Alpha)" = "";
          "Hide T3 Code" = "";
          "Minimize All" = "";
        };
      };

      "com.apple.finder" = {
        FXDesktopExtFoldersOnDesktop = false;
        FXDesktopCdRemovableDisksOnDesktop = false;
        FXDesktopDevicesOnDesktop = false;
        FXDesktopServersOnDesktop = false;
      };

      # Configure built-in trackpad using actual plist keys
      "com.apple.AppleMultitouchTrackpad" = customTrackpadSettings;

      # Configure Bluetooth trackpads (e.g., Magic Trackpad) using actual plist keys
      "com.apple.driver.AppleBluetoothMultitouch.trackpad" = customTrackpadSettings;
    };
  };

  # ============================================================================
  # Security
  # ============================================================================
  security.pam.services.sudo_local.touchIdAuth = true;

  security.sudo.extraConfig = ''
    # Define the secure execution path for sudo
    # It's important to include the standard system paths
    # as well as the path for Nix-Darwin system applications.
    Defaults secure_path="/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/run/current-system/sw/bin"
  '';

  sops = {
    # Default: common secrets for all hosts
    #defaultSopsFile = "${inputs.nix-secrets.secrets.files.shared}";

    # Add host‑specific secrets file
    #secretsFiles = [ "${inputs.nix-secrets.secrets.files.hosts.mac}" ];

    # On macOS, sops-nix expects a single key path
    #age.keyFile = "/etc/ssh/ssh_host_ed25519_key";

    # Define system secrets (example)
    secrets = {
      # sample placeholder
      # home_manager_api_key = {
      #   owner = "alc";
      # };
    };
  };

  # ============================================================================
  # Fonts
  # ============================================================================
  fonts.packages = with pkgs; [
    nerd-fonts.jetbrains-mono
    nerd-fonts.fira-code
    nerd-fonts.droid-sans-mono
    nerd-fonts.hack
  ];

  # ============================================================================
  # Spotlight
  # ============================================================================
  # Keep Spotlight indexing on: Spotlight and Tinycast's file search rely on it.
  # It was once disabled for Raycast, and that state persists until reversed.
  system.activationScripts.postActivation.text = ''
    mdutil -a -i on 2>/dev/null || true
  '';

  # ============================================================================
  # System State Version
  # ============================================================================
  system.stateVersion = 4;
}
