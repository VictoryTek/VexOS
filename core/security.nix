# Security defaults every role keeps (docs/adr/0007-no-personal-data-and-sops-secrets.md).
# tests/vm/desktop.nix asserts them on a running system.
{
  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
  };

  # Root is locked; administration goes through the primary user's sudo.
  users.users.root.hashedPassword = "!";
  security.sudo.wheelNeedsPassword = true;
}
