# Desktop role GNOME settings: blue accent, left autohide dock, favourites.
{ ... }:
{
  programs.dconf.profiles.user.databases = [
    {
      settings = {
        "org/gnome/desktop/interface".accent-color = "blue";
        "org/gnome/shell".favorite-apps = [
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
