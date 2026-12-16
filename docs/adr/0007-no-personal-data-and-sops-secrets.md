# 0007. No personal data in the distro; secrets through sops-nix

Status: proposed

## Context

vexos-nix installed its author's SSH key (`authorized_keys`) on every host, with password SSH and Tailscale on by default: anyone who installed it gave that key access. The user name (`nimda`), locale and timezone were hard-coded. Secrets were split between plaintext files in `/etc/nixos/secrets` and optional sops. The stateless role had an empty root password.

## Decision

The repository holds no personal data. The installer collects the user name, password, locale, timezone and SSH public keys, and writes them to the state file (keys) or to the system (password hash). Password SSH login is off. Root is locked on every role, including ephemeral; administration goes through the user's sudo.

Secrets go through sops-nix only, keyed from each host's SSH host key with age. There are no plaintext secret files.

Tailscale is a setting, off by default; the owner's machines turn it on in their state files.

## Consequences

- Installing VexOS grants no one access but the person installing it.
- With mutable users, NixOS sets root's locked password only when the account is created. The installer must therefore run `nixos-install --no-root-passwd`, and machines move to VexOS by reinstalling, never by switching an existing system over.
- Each host needs its sops keys set up before its first secret. `vexctl` handles that at install.
- The existing plaintext secrets on current servers are moved into sops at cutover.

## Enforced by

Partly enforced. The desktop VM test (`tests/vm/desktop.nix`) asserts root is locked, no account has an empty password, SSH refuses passwords and root, no SSH keys are baked into the build, and only SSH listens on TCP beyond loopback. Each new role's VM test repeats these assertions. Not yet enforced: a lint for plaintext secret paths, which lands with sops-nix in step 4.
