# AppImages run directly: binfmt hands them to appimage-run.
{ pkgs, ... }:
{
  programs.appimage = {
    enable = true;
    binfmt = true;
    package = pkgs.appimage-run.override { extraPkgs = p: [ p.libdeflate ]; };
  };
}
