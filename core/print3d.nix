# 3D printing applications (docs/adr/0036-print3d.md). All are Flatpaks, which
# core/flatpak.nix sets up and files in the app grid.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit ((import ../pkgs/craft-apps { inherit (pkgs) lib fetchurl; })) solidcraft;
in
{
  config = lib.mkIf config.vexos.print3d.enable {
    assertions = [
      {
        assertion = config.vexos.display && config.vexos.flatpak.enable;
        message = "vexos.print3d.enable installs Flatpak applications: it needs vexos.display and vexos.flatpak.enable on.";
      }
    ];

    services.flatpak.packages = [
      "org.blender.Blender"
      "com.orcaslicer.OrcaSlicer"
      # Parametric CAD; not on Flathub.
      {
        inherit (solidcraft) appId;
        sha256 = solidcraft.hash;
        bundle = "${solidcraft.bundle}";
      }
    ];
  };
}
