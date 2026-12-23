# Core: imported by every role (docs/adr/0011-layers-and-one-way-imports.md).
{
  imports = [
    ./options.nix
    ./boot.nix
    ./boot-discovery.nix
    ./containers.nix
    ./kernel.nix
    ./locale.nix
    ./network.nix
    ./nix.nix
    ./secrets.nix
    ./security.nix
    ./users.nix
    ./vex.nix
    ./gpu/base.nix
    ./gpu/amd.nix
    ./gpu/nvidia.nix
    ./gpu/intel.nix
    ./hardware/asus.nix
    ./hardware/razer.nix
    ./platform/metal.nix
    ./platform/qemu.nix
  ];
}
