# Nix daemon settings, binary caches and garbage collection for every role.
{ config, lib, ... }:
{
  system.stateVersion = config.vexos.stateVersion;

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];

    # The machine's own administrators; they may pass extra substituters.
    trusted-users = [
      "root"
      "@wheel"
    ];

    auto-optimise-store = true;

    # One build at a time, each on every core: no out-of-memory kills on small machines.
    max-jobs = lib.mkDefault 1;
    cores = 0;

    # Free store space during a build when the disk runs low.
    min-free = 1073741824;
    max-free = 5368709120;

    download-buffer-size = 524288000;
    keep-outputs = false;
    keep-derivations = false;
  };

  # A rebuild must not make the machine sluggish.
  nix.daemonCPUSchedPolicy = "idle";
  nix.daemonIOSchedClass = "idle";

  # Two weeks of generations: long enough to notice a regression after a
  # weekly update, short enough to keep the store small.
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 14d";
  };

  # After each collection, trim the journal to the same window. A failure
  # here (the leading "-") never fails nix-gc.service.
  systemd.services.nix-gc.serviceConfig.ExecStartPost =
    "-${config.systemd.package}/bin/journalctl --vacuum-time=14d";
}
