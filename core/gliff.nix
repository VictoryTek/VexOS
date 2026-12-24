# gliff, remote desktop over SSH (docs/adr/0024-gliff-remote-desktop.md). It mirrors a
# logged-in session, so only a machine with a display installs it. No port opens:
# the viewer connects through the SSH server.
{ config, lib, ... }:
{
  config = lib.mkIf (config.vexos.gliff.enable && config.vexos.display) {
    programs.gliff.enable = true;
  };
}
