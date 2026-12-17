# Secrets are decrypted by sops-nix with an age key derived from the host's
# ed25519 SSH key (docs/adr/0007-no-personal-data-and-sops-secrets.md).
{
  sops.age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
  # sops-nix would also import the host's RSA keys through GPG; age only.
  sops.gnupg.sshKeyPaths = [ ];
}
