{ config, ... }:
{
  system.stateVersion = config.vexos.stateVersion;

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    trusted-users = [ "@wheel" ];
  };
}
