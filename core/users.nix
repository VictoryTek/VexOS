# The primary user. Its password is set by the installer on the machine,
# never in this repo or in vexos.json.
{ config, ... }:
let
  cfg = config.vexos.user;
in
{
  users.mutableUsers = true;

  users.users.${cfg.name} = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "networkmanager"
    ];
    openssh.authorizedKeys.keys = cfg.sshKeys;
  };
}
