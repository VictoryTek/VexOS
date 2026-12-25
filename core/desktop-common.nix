# Desktop baseline: fonts, printing, Bluetooth, OpenVPN import, Wayland hints
# for Electron, portals (docs/adr/0023-gnome-desktop-baseline.md).
{
  config,
  lib,
  pkgs,
  ...
}:
{
  config = lib.mkIf config.vexos.display {
    fonts = {
      enableDefaultPackages = true;
      packages = with pkgs; [
        noto-fonts
        noto-fonts-cjk-sans
        noto-fonts-color-emoji
        liberation_ttf
        fira-code
        fira-code-symbols
        nerd-fonts.fira-code
        nerd-fonts.jetbrains-mono
      ];
      fontconfig.defaultFonts = {
        serif = [ "Noto Serif" ];
        sansSerif = [ "Noto Sans" ];
        monospace = [ "FiraCode Nerd Font Mono" ];
      };
    };

    services.printing.enable = lib.mkDefault true;

    hardware.bluetooth.enable = true;
    services.blueman.enable = true;

    # .ovpn import in GNOME Settings and nmcli.
    networking.networkmanager.plugins = [ pkgs.networkmanager-openvpn ];

    # Electron and Chromium apps render natively on Wayland.
    environment.sessionVariables = {
      NIXOS_OZONE_WL = "1";
      ELECTRON_OZONE_PLATFORM_HINT = "auto";
    };

    xdg.portal.enable = true;
  };
}
