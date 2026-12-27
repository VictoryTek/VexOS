# The same local module goes into the offline build and the installed machine.
{ lib, modulesPath, ... }:
{
  imports = [
    "${modulesPath}/testing/test-instrumentation.nix"
    "${modulesPath}/profiles/qemu-guest.nix"
    ./role-defaults.nix
  ];

  # The test machine keeps no firmware variables between boots.
  boot.loader.efi.canTouchEfiVariables = lib.mkOverride 50 false;
  boot.loader.limine.efiInstallAsRemovable = true;
}
