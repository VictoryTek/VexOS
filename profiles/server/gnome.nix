# Server role GNOME settings, used when `display` is on: yellow accent, left
# autohide dock, favourites.
{ config, lib, ... }:
{
  programs.dconf.profiles.user.databases = lib.mkIf config.vexos.display [
    {
      settings = {
        "org/gnome/desktop/interface".accent-color = "yellow";
        "org/gnome/shell".favorite-apps = [
          "brave-origin.desktop"
          "librewolf.desktop"
          "org.gnome.Nautilus.desktop"
          "org.gnome.Console.desktop"
        ];
        "org/gnome/shell/extensions/dash-to-dock" = {
          dock-position = "LEFT";
          autohide = true;
          intellihide = true;
        };
      };
    }
  ];
}
