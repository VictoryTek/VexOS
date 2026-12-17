{ config, ... }:
{
  system.stateVersion = config.vexos.stateVersion;

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];

    # ADR 0014: one place to swap for a self-hosted Harmonia.
    substituters = [ "https://cache.garnix.io" ];
    trusted-public-keys = [ "cache.garnix.io:CTFPyKSLcx5RMJKfLo5EEPUObbA78b0YQ2DTCJXqr9g=" ];
  };
}
