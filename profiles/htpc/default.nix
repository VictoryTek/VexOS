# HTPC role: the GNOME session with the VexTheater launcher on top, for a TV
# (docs/adr/0027-htpc-role.md).
{ config, lib, ... }:
{
  imports = [
    ../../core
    ./gnome.nix
    ./input.nix
    ./packages.nix
    ./security.nix
    ./system.nix
    ./theater.nix
  ];

  vexos.kernel = lib.mkDefault "lts";

  # A TV has no keyboard for a login prompt.
  services.displayManager.autoLogin = {
    enable = true;
    user = config.vexos.user.name;
  };

  assertions = [
    {
      assertion = config.vexos.display;
      message = "vexos.display is false, but the htpc role always runs a desktop session.";
    }
  ];
}
