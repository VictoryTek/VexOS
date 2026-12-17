{ config, ... }:
{
  services.example.environmentFile = config.sops.secrets.example.path;
  services.other.passwordFile = "${config.sops.secrets.other.path}";
  services.third.keyFile = null;
}
