# What `nixos-generate-config` writes on the installer test's disk, with the
# filesystem identifiers fixed so that the test can build the installed system
# ahead of time (tests/vm/installer.nix). The partition labels are the ones
# of profiles/desktop/disk-layout.nix.
{
  boot.initrd.availableKernelModules = [
    "virtio_pci"
    "virtio_blk"
    "btrfs"
    "vfat"
  ];

  fileSystems."/" = {
    device = "/dev/disk/by-partlabel/disk-main-root";
    fsType = "btrfs";
    options = [
      "subvol=@"
      "compress=zstd"
      "noatime"
    ];
  };
  fileSystems."/home" = {
    device = "/dev/disk/by-partlabel/disk-main-root";
    fsType = "btrfs";
    options = [
      "subvol=@home"
      "compress=zstd"
      "noatime"
    ];
  };
  fileSystems."/nix" = {
    device = "/dev/disk/by-partlabel/disk-main-root";
    fsType = "btrfs";
    options = [
      "subvol=@nix"
      "compress=zstd"
      "noatime"
    ];
  };
  fileSystems."/boot" = {
    device = "/dev/disk/by-partlabel/disk-main-ESP";
    fsType = "vfat";
    options = [ "umask=0077" ];
  };
}
