# gliff, remote desktop over SSH (docs/adr/0024-gliff-remote-desktop.md). It mirrors a
# logged-in session, so only a machine with a display installs it. No port opens:
# the viewer connects through the SSH server.
{ config, lib, ... }:
let
  ssh = config.services.openssh.settings;
in
{
  config = lib.mkMerge [
    (lib.mkIf (config.vexos.gliff.enable && config.vexos.display) {
      programs.gliff.enable = true;
    })
    # An SSH login stands in for the screen's password, so gliff unlocks the
    # screen only while sshd refuses passwords. This follows the module's own
    # flag, so it also holds where local.nix installs gliff. It reads the VexOS
    # setting: gliff's module sets sshd options from the unlock flag, so reading
    # those here recurses. The assertion covers an sshd option set directly.
    (lib.mkIf config.programs.gliff.enable {
      programs.gliff.unlockLockedScreen = lib.mkDefault (!config.vexos.ssh.passwordLogin);
      assertions = [
        {
          # Unset (null) means sshd allows it.
          assertion =
            config.programs.gliff.unlockLockedScreen
            -> ssh.PasswordAuthentication == false && ssh.KbdInteractiveAuthentication == false;
          message = "gliff would unlock the screen for a password SSH login. Set programs.gliff.unlockLockedScreen = false, or keep sshd key-only.";
        }
      ];
    })
  ];
}
