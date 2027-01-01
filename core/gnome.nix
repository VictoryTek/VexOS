# GNOME on GDM with the shared extension set and theme. Role profiles add the
# accent, the dock and the favourites through the same system dconf profile
# (docs/adr/0023-gnome-desktop-baseline.md).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  extensions =
    with pkgs.gnomeExtensions;
    [
      appindicator
      dash-to-dock
      alphabetical-app-grid
      gnome-40-ui-improvements
      nothing-to-say
      steal-my-focus-window
      caffeine
      blur-my-shell
      background-logo
      tiling-assistant
    ]
    ++ lib.optional config.vexos.tailscale.enable tailscale-status
    ++ lib.optional config.vexos.gaming.enable gamemode-shell-extension;

  gv = lib.gvariant;
  backgrounds = "file:///run/current-system/sw/share/backgrounds/vexos";
  pixmaps = "/run/current-system/sw/share/pixmaps";
in
{
  config = lib.mkIf config.vexos.display {
    services.desktopManager.gnome.enable = true;
    services.displayManager.gdm.enable = true;

    # A rebuild must not tear down the running session; GDM changes apply at next boot.
    systemd.services.display-manager.restartIfChanged = false;

    # With auto-login, GDM quits Plymouth 10s after the session registers if the shell
    # has not drawn yet. That quit switches to the empty VT1, where GDM then puts a
    # greeter in front of the session. Quitting first, keeping the splash on screen,
    # leaves GDM nothing to quit.
    systemd.services.display-manager.preStart =
      lib.mkIf (config.services.displayManager.autoLogin.enable && config.boot.plymouth.enable)
        ''
          ${config.boot.plymouth.package}/bin/plymouth quit --retain-splash || true
        '';

    # GNOME's built-in RDP server stays off.
    services.gnome.gnome-remote-desktop.enable = false;

    programs.dconf.enable = true;
    programs.dconf.profiles.user = {
      enableUserDb = true;
      databases = [
        {
          settings = {
            "org/gnome/desktop/background" = {
              picture-uri = "${backgrounds}/vex-bb-light.jxl";
              picture-uri-dark = "${backgrounds}/vex-bb-dark.jxl";
              picture-options = "zoom";
            };
            "org/gnome/desktop/interface" = {
              cursor-theme = "Bibata-Modern-Classic";
              icon-theme = "kora";
              clock-format = "12h";
              color-scheme = "prefer-dark";
            };
            "org/gnome/desktop/wm/preferences".button-layout = "appmenu:minimize,maximize,close";
            "org/gnome/desktop/screensaver" = {
              lock-enabled = false;
              lock-delay = gv.mkUint32 0;
            };
            "org/gnome/session".idle-delay = gv.mkUint32 300;
            "org/gnome/settings-daemon/plugins/housekeeping".donation-reminder-enabled = false;
            "org/gnome/system/dns-sd".display-local = "merged";
            "org/fedorahosted/background-logo-extension" = {
              logo-file = "${pixmaps}/vex-background-logo.svg";
              logo-file-dark = "${pixmaps}/vex-background-logo-dark.svg";
              logo-always-visible = true;
            };
            "org/gnome/shell/extensions/nothing-to-say" = {
              keybinding-toggle-mute = gv.mkEmptyArray gv.type.string;
              icon-visibility = "always";
            };
            "org/gnome/shell".enabled-extensions = map (e: e.extensionUuid) extensions;
          };
        }
      ];
    };

    xdg.portal.extraPortals = [ pkgs.xdg-desktop-portal-gnome ];

    environment.gnome.excludePackages = with pkgs; [
      gnome-tour
      gnome-connections
      gnome-contacts
      gnome-maps
      gnome-music
      gnome-user-docs
      yelp
      epiphany
      geary
      xterm
    ];

    services.xserver.excludePackages = [ pkgs.xterm ];

    environment.systemPackages =
      with pkgs;
      [
        gnome-tweaks
        dconf-editor
        # The system dconf profile names these before the user session starts.
        bibata-cursors
        kora-icon-theme
      ]
      # The Flatpak set carries Extension Manager (core/flatpak.nix).
      ++ lib.optional (!config.vexos.flatpak.enable) gnome-extension-manager
      ++ extensions;
  };
}
