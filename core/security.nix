# Security defaults every role keeps (docs/adr/0007-no-personal-data-and-sops-secrets.md).
# tests/vm/desktop.nix asserts them on a running system.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = config.vexos.ssh.passwordLogin;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
  };

  # Root is locked; administration goes through the primary user's sudo.
  users.users.root.hashedPassword = "!";
  security.sudo.wheelNeedsPassword = true;

  # AppArmor confines what ships a profile; unconfined programs keep running.
  security.apparmor = {
    enable = true;
    killUnconfinedConfinables = false;
    packages = [ pkgs.apparmor-profiles ];
  };
  environment.systemPackages = [ pkgs.apparmor-utils ];

  # The audit daemon with the NixOS default rule set (no rules loaded at boot).
  security.auditd.enable = config.vexos.audit.enable;
  # auditd never rotates unless told to: keep five files of 8 MiB. A
  # machine's local.nix can set other values.
  security.auditd.settings = {
    max_log_file = lib.mkDefault 8;
    num_logs = lib.mkDefault 5;
    max_log_file_action = lib.mkDefault "ROTATE";
  };
}
