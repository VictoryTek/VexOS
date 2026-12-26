# The standard disk layout, applied by `vexctl install` through disko. Each
# role that uses it imports it from its profiles/<role>/disk-layout.nix.
# One GPT disk that boots on UEFI and BIOS: a BIOS boot partition, an ESP, and
# one btrfs partition with subvolumes for the system, /home and /nix.
# The partition labels (disk-main-ESP, disk-main-root) are what an interrupted
# install is recognised by; vexctl/src/install.rs reads them.
{ disk, ... }:
{
  disko.devices.disk.main = {
    type = "disk";
    device = disk;
    content = {
      type = "gpt";
      partitions = {
        boot = {
          size = "1M";
          type = "EF02";
          priority = 1;
        };
        ESP = {
          size = "1G";
          type = "EF00";
          priority = 2;
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
        root = {
          size = "100%";
          content = {
            type = "btrfs";
            extraArgs = [ "-f" ];
            subvolumes = {
              "@" = {
                mountpoint = "/";
                mountOptions = [
                  "compress=zstd"
                  "noatime"
                ];
              };
              "@home" = {
                mountpoint = "/home";
                mountOptions = [
                  "compress=zstd"
                  "noatime"
                ];
              };
              "@nix" = {
                mountpoint = "/nix";
                mountOptions = [
                  "compress=zstd"
                  "noatime"
                ];
              };
            };
          };
        };
      };
    };
  };
}
