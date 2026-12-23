# Performance tuning, swap and btrfs maintenance every role keeps.
# tests/vm/desktop.nix asserts the running values.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  rootIsBtrfs = (config.fileSystems ? "/") && config.fileSystems."/".fsType == "btrfs";
in
{
  config = lib.mkMerge [
    {
      # Kyber suits NVMe and SATA SSDs; udev is the supported way to set it.
      services.udev.extraRules = ''
        ACTION=="add|change", KERNEL=="nvme*|sd*", ATTR{queue/scheduler}="kyber"
      '';

      zramSwap = {
        enable = true;
        algorithm = "lz4";
        memoryPercent = 50;
      };

      powerManagement.cpuFreqGovernor = lib.mkDefault "schedutil";

      boot.kernel.sysctl = {
        "net.core.default_qdisc" = "fq";
        "net.ipv4.tcp_congestion_control" = "bbr";
        "vm.swappiness" = 10;
        "vm.dirty_ratio" = 20;
        "vm.dirty_background_ratio" = 5;
        # Game engines, IDEs and Electron apps watch many files.
        "fs.inotify.max_user_watches" = 524288;
        "fs.inotify.max_user_instances" = 8192;
        "net.core.rmem_max" = 16777216;
        "net.core.wmem_max" = 16777216;
        # Sync, remount read-only and reboot only: enough to recover from a lockup.
        "kernel.sysrq" = 176;
      };

      boot.tmp = {
        useTmpfs = lib.mkDefault true;
        tmpfsSize = lib.mkDefault "50%";
      };
    }

    # A guest's disk is the host's; a swapfile there only wastes it.
    (lib.mkIf (config.vexos.swap.enable && config.vexos.platform == "metal") {
      swapDevices = [
        {
          device = "/var/lib/swapfile";
          size = 8192;
        }
      ];
    })

    (lib.mkIf rootIsBtrfs {
      services.btrfs.autoScrub = {
        enable = true;
        interval = "monthly";
        fileSystems = [ "/" ];
      };
      environment.systemPackages = [ pkgs.btrfs-progs ];
    })
  ];
}
