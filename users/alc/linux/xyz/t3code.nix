{
  config,
  configDir,
  lib,
  pkgs,
  ...
}: let
  mkWebLauncher = name: url:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [pkgs.xdg-utils];
      text = ''
        exec xdg-open ${lib.escapeShellArg url}
      '';
    };
  webLauncher = mkWebLauncher "t3code-web" "https://t3code.alc.xyz";
  bnWebLauncher = mkWebLauncher "t3code-bn-web" "https://t3code-bn.alc.xyz";

  # The desktop app is only a client here: it connects to the headless
  # servers over loopback (127.0.0.1:3773 and :3774, added once under
  # Settings > Connections with a `t3 pair` token) and never starts its own.
  # Its state lives apart from the servers' base directories, since a desktop
  # app pointed at a running server's base directory refuses to start.
  desktopHome = "${config.home.homeDirectory}/.t3-desktop";
  desktopSettings = "${desktopHome}/userdata/desktop-settings.json";
  # Follow the server's executable, so client and server change together.
  aiStackProfile = "${config.home.homeDirectory}/.local/state/nix/profiles/ai-stack";
  desktopExecutable = "${aiStackProfile}/bin/t3code-desktop";
  # The ai-stack profile's share/ is not on XDG_DATA_DIRS, so name its icon
  # by path rather than relying on a t3code package in the home profile.
  desktopIcon = "${aiStackProfile}/share/icons/hicolor/512x512/apps/t3code.png";
  desktopLauncher = pkgs.writeShellApplication {
    name = "t3code-desktop";
    text = ''
      export T3CODE_HOME=${lib.escapeShellArg desktopHome}
      # Nix replaces the app; its own updater must not.
      export T3CODE_DISABLE_AUTO_UPDATE=1
      exec ${lib.escapeShellArg desktopExecutable} "$@"
    '';
  };
in {
  imports = ["${configDir}/modules/home-manager/services/t3code/default.nix"];

  # Both historical command names open the desktop client; `t3code-web` keeps
  # the browser route for when the app is unavailable.
  home.file = {
    ".local/bin/t3code" = {
      executable = true;
      source = "${desktopLauncher}/bin/t3code-desktop";
    };
    ".local/bin/t3code-desktop" = {
      executable = true;
      source = "${desktopLauncher}/bin/t3code-desktop";
    };
    ".local/bin/t3code-web" = {
      executable = true;
      source = "${webLauncher}/bin/t3code-web";
    };
  };

  # The app writes this file itself (window bounds, preferences), so merge the
  # one setting that matters instead of linking a read-only copy.
  home.activation.t3codeDesktopClientOnly = lib.hm.dag.entryAfter ["writeBoundary"] ''
    settings=${lib.escapeShellArg desktopSettings}
    run mkdir -p "$(dirname "$settings")"
    if [ -s "$settings" ] && ${pkgs.jq}/bin/jq -e 'type == "object"' "$settings" >/dev/null 2>&1; then
      current=$(${pkgs.jq}/bin/jq -c . "$settings")
    else
      current='{}'
    fi
    if [ "$(printf '%s' "$current" | ${pkgs.jq}/bin/jq '.localEnvironmentEnabled')" != false ]; then
      if [[ -v DRY_RUN ]]; then
        echo "Would turn off the T3 desktop app's own server in $settings"
      else
        printf '%s' "$current" | ${pkgs.jq}/bin/jq '.localEnvironmentEnabled = false' > "$settings.tmp"
        mv "$settings.tmp" "$settings"
      fi
    fi
  '';

  xdg.desktopEntries.t3code = {
    name = "T3 Code (xyz)";
    comment = "T3 Code desktop app for the headless servers on xyz";
    icon = desktopIcon;
    exec = "${desktopLauncher}/bin/t3code-desktop";
    categories = ["Development"];
    settings = {
      TryExec = "${desktopLauncher}/bin/t3code-desktop";
      StartupWMClass = "com.t3tools.T3Code";
    };
  };
  xdg.desktopEntries.t3code-web = {
    name = "T3 Code web (xyz)";
    comment = "Open the headless T3 Code service on xyz in the browser";
    icon = desktopIcon;
    exec = "${webLauncher}/bin/t3code-web";
    categories = ["Development"];
    settings.TryExec = "${webLauncher}/bin/t3code-web";
  };
  xdg.desktopEntries.t3code-bn = {
    name = "T3 Code work web (xyz)";
    comment = "Open the work T3 Code instance on xyz in the browser";
    icon = desktopIcon;
    exec = "${bnWebLauncher}/bin/t3code-bn-web";
    categories = ["Development"];
    settings.TryExec = "${bnWebLauncher}/bin/t3code-bn-web";
  };

  services.t3code = {
    enable = true;
    port = 3773;
    # Work projects get their own server, so they never mix with
    # personal projects in the sidebar.
    instances.bn.port = 3774;
    # Programs such as tsc keep Node's compile cache in TMPDIR, and every
    # `nix develop` has a new one. So each call wrote a cache that nothing read
    # again, 14 GiB in three days. Without it they start as fast. One shared
    # NODE_COMPILE_CACHE would save 35 ms a call, but turns the cache on for
    # every Node program, which makes V8's test coverage less precise.
    agentSessionVariables.NODE_DISABLE_COMPILE_CACHE = "1";
    # Several `nix` evaluations at once, up to 18 GiB each, filled the host's
    # 62.3 GiB four times on 25 and 26 December 2026. CI and the nix-daemon
    # may take 39.9 GiB (ADR-0108), so agents get about half. One large
    # evaluation fits beside other work, two do not.
    agentMemory = {
      max = "32G";
      swapMax = "4G";
    };
    autoUpdate = {
      packageFlakeUri = "git+https://git.alc.xyz/alcxyz/nix-packages.git?ref=promoted";
    };
  };
}
