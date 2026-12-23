# Desktop role: GNOME on GDM.
{ config, lib, ... }:
{
  imports = [
    ../../core
    ./security.nix
  ];

  vexos.kernel = lib.mkDefault "latest";

  assertions = [
    {
      assertion = config.vexos.display;
      message = "vexos.display is false, but the desktop role always runs a desktop session.";
    }
  ];

  services.desktopManager.gnome.enable = true;
  services.displayManager.gdm.enable = true;
}
