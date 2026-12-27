# Server role: one role for machines with a desktop session and without
# (docs/adr/0028-server-role.md). `display` picks which; core drops every GUI
# part when it is off.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  imports = [
    ../../core
    ./gnome.nix
  ];

  vexos.kernel = lib.mkDefault "lts";
  vexos.audit.enable = lib.mkDefault true;

  # Without a compositor the kernel console is the only screen. A KMS driver
  # switches it to the display's native resolution, where the default font is
  # unreadably small: load a large one in the initrd, before the driver starts.
  console = lib.mkIf (!config.vexos.display) {
    earlySetup = true;
    packages = [ pkgs.terminus_font ];
    font = "ter-v32n";
  };
}
