{ config, ... }:
{
  networking = {
    hostName = config.vexos.hostName;
    networkmanager.enable = true;
    firewall.enable = true;
  };
}
