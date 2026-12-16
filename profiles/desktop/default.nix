# Desktop role: GNOME on GDM.
{ lib, ... }:
{
  imports = [ ../../core ];

  vexos.kernel = lib.mkDefault "latest";

  services.desktopManager.gnome.enable = true;
  services.displayManager.gdm.enable = true;
}
