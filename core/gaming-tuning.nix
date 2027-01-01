# The kernel side of gaming (docs/adr/0033-gaming.md).
{ config, lib, ... }:
{
  config = lib.mkIf config.vexos.gaming.enable {
    boot.kernelParams = [
      # The lowest latency.
      "preempt=full"
      # Some Windows games lock across cache lines, which the detection slows.
      "split_lock_detect=off"
    ];

    # Proton games and their anti-cheat map far more memory areas than the
    # default allows. SteamOS's value.
    boot.kernel.sysctl."vm.max_map_count" = 2147483642;

    # Huge pages only for programs that ask for them.
    systemd.tmpfiles.rules = [
      "w /sys/kernel/mm/transparent_hugepage/enabled - - - - madvise"
      "w /sys/kernel/mm/transparent_hugepage/defrag - - - - defer+madvise"
    ];

    # LAVD, the scheduler SteamOS uses, made for games.
    services.scx-loader = {
      enable = true;
      config.default_sched = "scx_lavd";
    };

    # Under memory pressure, end the programs that cause it before the machine
    # stops responding.
    systemd.oomd = {
      enableRootSlice = true;
      enableUserSlices = true;
    };
  };
}
