{ config, pkgs, ... }:
{
  boot.kernelPackages =
    {
      latest = pkgs.linuxPackages_latest;
      lts = pkgs.linuxPackages;
    }
    .${config.vexos.kernel};
}
