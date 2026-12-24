# Shell setup for every machine: aliases, direnv and git defaults, system-wide
# because home-manager is not an input (docs/adr/0026-desktop-packages-and-browsers.md).
{ config, lib, ... }:
{
  environment.shellAliases = {
    ll = "ls -la";
    ".." = "cd ..";
    sshstatus = "systemctl status sshd";
  }
  // lib.optionalAttrs config.vexos.tailscale.enable {
    ts = "tailscale";
    tss = "tailscale status";
    tsip = "tailscale ip";
  };

  programs.direnv = {
    enable = true;
    nix-direnv.enable = true;
  };

  # No identity: git's own prompt asks for it, and it is personal data.
  programs.git = {
    enable = true;
    config = {
      init.defaultBranch = "main";
      pull.rebase = true;
      push.autoSetupRemote = true;
    };
  };
}
