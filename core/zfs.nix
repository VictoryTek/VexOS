# ZFS pools (docs/adr/0030-zfs-pools.md). Inert until storage.zfs.enable, apart
# from the host id, which a machine keeps. tests/vm/zfs.nix runs it.
{
  config,
  lib,
  ...
}:
let
  cfg = config.vexos.storage.zfs;
  module = config.boot.kernelPackages.${config.boot.zfs.package.kernelModuleAttribute};
in
{
  config = lib.mkMerge [
    { programs.vex.fragments = [ ./zfs-enable.just ]; }
    (lib.mkIf (cfg.hostId != null) { networking.hostId = cfg.hostId; })
    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = cfg.hostId != null;
          message = "vexos.storage.zfs.enable needs vexos.storage.zfs.hostId: `vex zfs-enable` sets both.";
        }
        {
          assertion = !module.meta.broken;
          message = "ZFS does not support this kernel yet: set vexos.kernel to lts.";
        }
      ];

      boot.supportedFilesystems.zfs = true;
      boot.zfs = {
        extraPools = cfg.pools;
        # The root filesystem is never on a pool.
        forceImportRoot = false;
      };

      # A scrub of no pool fails.
      services.zfs.autoScrub = lib.mkIf (cfg.pools != [ ]) {
        enable = true;
        inherit (cfg) pools;
        interval = "monthly";
      };

      programs.vex.fragments = [ ./zfs.just ];
    })
  ];
}
