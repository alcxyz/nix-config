{
  closeActiveWindowScript,
  config,
  configDir,
  lib,
  mailWorkspaceScript,
}: {
  assertions = let
    luaBinds = builtins.readFile "${configDir}/users/alc/configs/hypr/binds.lua";
    luaDwindleBinds = builtins.readFile "${configDir}/users/alc/configs/hypr/binds-dwindle.lua";
    luaConfig = builtins.readFile "${configDir}/users/alc/configs/hypr/hyprland.lua";
    luaScrollingBinds = builtins.readFile "${configDir}/users/alc/configs/hypr/binds-scrolling.lua";
    hostLuaConfig = config.programs.hyprland.managed.extraLuaConfig;
  in [
    {
      assertion =
        lib.all (name: config.programs.hyprland.managed.extraLuaFiles ? ${name}) ["hyprscratch.lua" "hyprscratch-config.lua"]
        && config.programs.hyprscratch.settings.scratchpads ? dropterm
        && lib.hasInfix ''require("hyprscratch-config")'' hostLuaConfig
        && lib.hasInfix ''hl.bind("ALT + SPACE", hl.dsp.exec_cmd("dropterm-toggle"))'' luaBinds;
      message = "Alt+Space must reach a dropterm scratchpad whose hyprscratch Lua modules are part of the immutable session.";
    }
    {
      assertion =
        lib.hasInfix ''hl.bind("SUPER + SHIFT + ESCAPE", hl.dsp.window.move({ workspace = "special:special" }))'' luaBinds
        && !lib.hasInfix ''hl.bind("SUPER + SHIFT + escape", hl.dsp.exit())'' luaBinds;
      message = "Super+Shift+Escape must follow a window to the special workspace and must never exit the session.";
    }
    {
      assertion = lib.hasInfix ''hl.bind("SUPER + SHIFT + Q", hl.dsp.exec_cmd(lock .. " --display-off-immediately"))'' luaBinds;
      message = "Super+Shift+Q must lock with immediate display power-off.";
    }
    {
      assertion = lib.hasInfix ''hl.bind("XF86ScreenSaver", hl.dsp.exec_cmd(lock))'' luaBinds;
      message = "The screen-saver key must use the normal lock-screen path.";
    }
    {
      assertion =
        lib.hasInfix ''hl.bind("SUPER + T", hl.dsp.exec_cmd("hyprland-mail-workspace"))'' luaBinds
        && lib.hasInfix ''workspace=9'' mailWorkspaceScript
        && lib.hasInfix ''.class == "thunderbird" or .initialClass == "thunderbird"'' mailWorkspaceScript
        && lib.hasInfix ''hl.dsp.exec_cmd(\"thunderbird\", { workspace = \"$workspace silent\" })'' mailWorkspaceScript
        && lib.hasInfix ''hyprctl dispatch exec "[workspace $workspace silent] thunderbird"'' mailWorkspaceScript
        && !lib.hasInfix ''t3code-desktop'' luaBinds
        && !lib.hasInfix ''SUPER + M", hl.dsp.exec_cmd("hyprland-mail-workspace")'' luaBinds
        && lib.hasInfix ''SUPER + M", hl.dsp.layout("focus")'' luaDwindleBinds;
      message = "Super+T must normalize Thunderbird onto its unpinned workspace 9 without displacing layout bindings or launching T3 Code.";
    }
    {
      assertion =
        lib.hasInfix ''hl.bind("SUPER + B", hl.dsp.exec_cmd("zen --no-remote -profile /home/alc/.zen/alcxyz"))'' luaBinds
        && lib.hasInfix ''hl.bind("SUPER + V", hl.dsp.exec_cmd('brave-origin --profile-directory="Default" --remote-debugging-port=9223'))'' luaBinds
        && lib.hasInfix ''local brave_workspace = "name:brave"'' luaBinds
        && lib.hasInfix ''hl.bind("SUPER + X", function()'' luaBinds
        && lib.hasInfix ''w.class == "brave-origin" and w.workspace and w.workspace.name == "brave"'' luaBinds
        && lib.hasInfix ''{ workspace = brave_workspace .. " silent" }'' luaBinds
        && lib.hasInfix ''hl.bind("SUPER + SHIFT + X", hl.dsp.window.move({ workspace = brave_workspace }))'' luaBinds
        && lib.hasInfix ''hl.bind("SUPER + ALT + X", hl.dsp.window.move({ workspace = brave_workspace, follow = false }))'' luaBinds
        && lib.hasInfix ''hl.bind("SUPER + SHIFT + N", hl.dsp.exec_cmd("dms ipc call notifications open"))'' luaBinds
        && lib.hasInfix ''hl.bind("SUPER + O", hl.dsp.exec_cmd("dms ipc call hypr toggleOverview"))'' luaBinds
        && lib.hasInfix ''hl.bind("SUPER + N", hl.dsp.exec_cmd("dms ipc call notepad toggle"))'' luaBinds;
      message = "Browser and infrequent utility shortcuts must remain stable.";
    }
    {
      assertion =
        lib.hasInfix ''hl.bind("SUPER + E", hl.dsp.focus({ workspace = 7 }))'' luaBinds
        && lib.hasInfix ''hl.bind("SUPER + SHIFT + E", hl.dsp.window.move({ workspace = 7 }))'' luaBinds
        && lib.hasInfix ''hl.bind("SUPER + ALT + E", hl.dsp.window.move({ workspace = 7, follow = false }))'' luaBinds
        && lib.hasInfix ''hl.bind("SUPER + G", hl.dsp.focus({ workspace = 8 }))'' luaBinds
        && lib.hasInfix ''hl.bind("SUPER + SHIFT + G", hl.dsp.window.move({ workspace = 8 }))'' luaBinds
        && lib.hasInfix ''hl.bind("SUPER + ALT + G", hl.dsp.window.move({ workspace = 8, follow = false }))'' luaBinds
        && lib.hasInfix ''workspace = "7"'' luaConfig
        && lib.hasInfix ''default_name = "steam"'' luaConfig
        && lib.hasInfix ''workspace = "8"'' luaConfig
        && lib.hasInfix ''default_name = "battle-net"'' luaConfig;
      message = "The unpinned Steam and Battle.net workspaces and their complete letter-based workspace shortcuts must remain declarative.";
    }
    {
      assertion =
        lib.hasInfix ''window.class == "steam_app_default"'' luaBinds
        && lib.hasInfix ''window.title == "Battle.net"'' luaBinds
        && lib.hasInfix ''hl.dsp.exec_cmd("hyprland-close-active-window")'' luaBinds
        && lib.hasInfix ''[[ "$active_class" == steam_app_default && "$active_title" == Battle.net ]]'' closeActiveWindowScript
        && lib.hasInfix ''[[ "$cgroup" == */umu-app-battle-net.service ]]'' closeActiveWindowScript
        && lib.hasInfix ''.title == "Heroes of the Storm"'' closeActiveWindowScript
        && lib.hasInfix ''exec hyprctl dispatch killactive'' closeActiveWindowScript
        && !lib.hasInfix ''hl.bind("SUPER + W", hl.dsp.window.close())'' luaBinds;
      message = "Super+W must preserve normal window closing unless the focused window is exactly Battle.net.";
    }
    {
      assertion =
        lib.hasInfix ''hl.bind("SUPER + CTRL + " .. key, remote_workspace_action(i))'' luaBinds
        && lib.hasInfix ''hl.bind("CTRL + " .. key, fkey_action(i, true))'' luaBinds
        && lib.hasInfix ''monitor:set_workspace({ workspace = workspace })'' luaBinds
        && lib.hasInfix ''restore_focus_after(function()'' luaBinds
        && lib.hasInfix ''hl.timer(function()'' luaBinds
        && !lib.hasInfix ''fkey_handler.sh'' luaBinds;
      message = "Lua workspace binds must support no-focus remote switching from the number row and F-keys without the legacy shell handler.";
    }
    {
      assertion =
        lib.hasInfix ''workspace = "special:special"'' hostLuaConfig
        && lib.hasInfix ''gaps_in = 0'' hostLuaConfig
        && lib.hasInfix ''gaps_out = 0'' hostLuaConfig
        && lib.hasInfix ''border_size = 0'' hostLuaConfig
        && lib.hasInfix ''name = "shared-special-workspace-opaque"'' hostLuaConfig
        && lib.hasInfix ''match = { workspace = "name:special:special" }'' hostLuaConfig
        && lib.hasInfix ''opacity = "1.0 override 1.0 override 1.0 override"'' hostLuaConfig
        && lib.hasInfix ''name = "moonlight-native-half-width"'' hostLuaConfig
        && lib.hasInfix ''class = "^com.moonlight_stream.Moonlight$"'' hostLuaConfig
        && lib.hasInfix ''scrolling_width = 0.5'' hostLuaConfig;
      message = "The shared special workspace must retain exact geometry and fully opaque windows.";
    }
    {
      assertion =
        !config.programs.hyprland.managed.liveConfigEditing
        && lib.hasInfix ''os.getenv("HYPRLAND_CONFIG_DIR")'' luaConfig;
      message = "xyz must start Hyprland from an immutable session configuration instead of the mutable workspace.";
    }
    {
      assertion =
        lib.hasInfix ''explicit_column_widths = "0.25,0.333,0.5,0.666,1"'' luaConfig
        && lib.hasInfix ''workspace = "10"'' luaConfig
        && lib.hasInfix ''local frontend_viewport_widths = { 390, 430, 768, 900, 1024, 1280, 1440, 1920 }'' luaScrollingBinds
        && lib.hasInfix ''{ "SUPER + C", "center" }'' luaScrollingBinds
        && lib.hasInfix ''rawget(_G, "alc_scrolling_column_widths_by_monitor")'' luaScrollingBinds
        && lib.hasInfix ''["HDMI-A-1"] = { 0.5, 0.666, 1 }'' hostLuaConfig;
      message = "xyz must retain context-aware scrolling widths and focused-column centering.";
    }
    {
      assertion =
        lib.all (hyprConfig: !lib.hasInfix "Heroes of the Storm" hyprConfig) [
          luaBinds
          luaConfig
        ]
        && lib.hasInfix ''name = "steam-client-workspace"'' hostLuaConfig
        && lib.hasInfix ''name = "battle-net-gaming-workspace"'' hostLuaConfig
        && lib.hasInfix ''name = "wine-desktop-gaming-workspace"'' hostLuaConfig
        && lib.hasInfix ''name = "heroes-gaming-workspace"'' hostLuaConfig
        && lib.hasInfix ''workspace = "8 silent"'' hostLuaConfig
        && builtins.match ".*name = \"heroes-gaming-workspace\",[^}]*}[^}]*border_size = 0,[^}]*}.*" hostLuaConfig != null
        && builtins.match ".*name = \"battle-net-gaming-workspace\",[^}]*}[^}]*float = true,[^}]*size = \"1600 1376\",[^}]*}.*" hostLuaConfig != null
        && !lib.hasInfix ''suppress_event = "fullscreen"'' hostLuaConfig
        && !lib.hasInfix ''sync_fullscreen'' hostLuaConfig
        && !lib.hasInfix ''size = "3440 1440"'' hostLuaConfig
        && !lib.hasInfix ''move = "840 1456"'' hostLuaConfig;
      message = "Game rules must retain workspace routing, Heroes-only border removal and the floating Battle.net launcher size; geometry, focus, fullscreen, and pointer repairs must remain event-scoped.";
    }
  ];
}
