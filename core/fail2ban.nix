# fail2ban on the SSH jail, with repeat offenders banned for a week. Every value
# is a default: a role or a machine's local.nix overrides it.
{ lib, ... }:
{
  services.fail2ban = {
    enable = lib.mkDefault true;
    maxretry = lib.mkDefault 5;
    bantime = lib.mkDefault "1h";
    jails.recidive.settings = {
      enabled = lib.mkDefault true;
      filter = lib.mkDefault "recidive";
      maxretry = lib.mkDefault 3;
      findtime = lib.mkDefault 86400;
      bantime = lib.mkDefault 604800;
    };
  };
}
