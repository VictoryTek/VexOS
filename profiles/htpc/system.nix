# HTPC background jobs: maintenance runs early on Monday at idle priority, so
# it stays away from playback. No file indexer, printing or update downloads.
{ lib, ... }:
let
  idle = {
    CPUSchedulingPolicy = "idle";
    IOSchedulingClass = "idle";
  };
in
{
  # core/nix.nix sets "weekly" (Monday 00:00); same day, later hour.
  nix.gc.dates = lib.mkOverride 90 "Mon *-*-* 04:00:00";
  nix.gc.persistent = true;

  nix.optimise = {
    automatic = true;
    dates = [ "Mon *-*-* 04:30:00" ];
    persistent = true;
  };

  services.fstrim.interval = "Mon *-*-* 05:00:00";
  # util-linux's fstrim.timer adds a randomized delay of 100 minutes; drop it so
  # the trim stays in the early-morning window.
  systemd.timers.fstrim.timerConfig = {
    Persistent = true;
    RandomizedDelaySec = "0";
  };

  # nix-optimise already runs at idle priority.
  systemd.services.nix-gc.serviceConfig = idle;
  systemd.services.fstrim.serviceConfig = idle;

  # The role has one auto-login user, so turning the indexer off system-wide is
  # the same as turning it off for that user.
  services.gnome.localsearch.enable = false;
  services.printing.enable = lib.mkOverride 90 false;

  programs.dconf.profiles.user.databases = [
    { settings."org/gnome/software".download-updates = false; }
  ];
}
