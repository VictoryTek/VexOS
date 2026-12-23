# Razer peripherals, opt-in with vexos.hardware.razer.enable: the OpenRazer
# kernel driver and daemon for keyboards, mice and headsets, and the
# Polychromatic GUI for lighting and DPI. The daemon runs per user, for the
# primary user.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  config = lib.mkIf config.vexos.hardware.razer.enable {
    hardware.openrazer = {
      enable = true;
      users = [ config.vexos.user.name ];
      syncEffectsEnabled = true;
      devicesOffOnScreensaver = true;
    };
    environment.systemPackages = [ pkgs.polychromatic ];
  };
}
