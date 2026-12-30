# /etc/nixos/local.nix of the updater test's machine, in the release it starts
# on and the one it updates to (tests/vm/update.nix). The VM has no network.
{ lib, ... }:
{
  imports = [ ./installer-local.nix ];

  nix.settings = {
    substituters = lib.mkOverride 50 [ ];
    flake-registry = "";
    connect-timeout = 1;
  };
  # It downloads from Flathub, and a failed unit fails the activation.
  systemd.services.flatpak-managed-install.enable = false;
}
