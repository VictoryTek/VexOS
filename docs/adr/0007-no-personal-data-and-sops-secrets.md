# 0007. No personal data in the distro; secrets through sops-nix

Status: proposed

## Context

vexos-nix installed its author's SSH key (`authorized_keys`) on every host, with password SSH and Tailscale on by default: anyone who installed it gave that key access. The user name (`nimda`), locale and timezone were hard-coded. Secrets were split between plaintext files in `/etc/nixos/secrets` and optional sops. The stateless role had an empty root password.

## Decision

The repository holds no personal data. The installer collects the user name, password, locale, timezone and whether SSH password login is allowed, and writes them to the state file (all but the password) or to the system (password hash). SSH public keys are added later through `user.sshKeys`. Password SSH login is off unless `vexos.ssh.passwordLogin` turns it on for the machine. Root is locked on every role, including ephemeral; administration goes through the user's sudo.

Secrets go through sops-nix only (`inputs.sops-nix`), keyed from each host's ed25519 SSH host key with age. The encrypted file is `secrets.yaml` next to `vexos.json` on the machine, never in this repository. There are no plaintext secret files: options that take a secret file get `config.sops.secrets.<name>.path`.

Tailscale is a setting, off by default; the owner's machines turn it on in their state files.

## Consequences

- Installing VexOS grants no one access but the person installing it.
- With mutable users, NixOS sets root's locked password only when the account is created. The installer must therefore run `nixos-install --no-root-passwd`, and machines move to VexOS by reinstalling, never by switching an existing system over.
- Each host needs its sops keys set up before its first secret. `vexctl` handles that at install.
- The existing plaintext secrets on current servers are moved into sops at cutover.

## Enforced by

Enforced. `scripts/ci/lint.sh` fails on a secret-file option (`passwordFile`, `environmentFile`, `keyFile` and similar) set to a literal path, and on any mention of the old plaintext secrets directory; `scripts/ci/test-lints.sh` checks it rejects `tests/lint/plaintext-secret-dir` and `tests/lint/plaintext-secret-path`, and accepts `tests/lint/sops-secret-ok`. The `vm-secrets` test decrypts a sops secret on a booted system. The desktop, HTPC and both server VM configurations share the checks in `tests/vm/common.py`. They remove the test harness's empty root password and verify that root is locked, no account has an empty password, no authorized keys ship with the system, SSH rejects password and root login, the configured locale and time zone apply, and only SSH listens on TCP beyond loopback. A second desktop node and the installed disks explicitly enable SSH password login and verify that root login stays off.
