# HTPC role GNOME settings: orange accent, left autohide dock, favourites.
{ ... }:
{
  programs.dconf.profiles.user.databases = [
    {
      settings = {
        "org/gnome/desktop/interface".accent-color = "orange";
        "org/gnome/shell".favorite-apps = [
          "brave-origin.desktop"
          "librewolf.desktop"
          "plex-htpc.desktop"
          "org.gnome.Nautilus.desktop"
          "org.gnome.Console.desktop"
          "io.github.vextheater.desktop"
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
