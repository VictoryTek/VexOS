# 0007. No personal data in the distro; secrets through sops-nix

Status: proposed. [0022](0022-network-settings.md) supersedes the Tailscale default below. The daemon defaults to on and joining needs a login. The reinstall-only advice conflicts with the implemented installed-NixOS mode in [0018](0018-installer.md), which explicitly locks root. In-place legacy import and account handling remain proposed in [0020](0020-migration-from-vexos-nix.md).

## Context

vexos-nix installed its author's SSH key (`authorized_keys`) on every host, with password SSH and Tailscale on by default: anyone who installed it gave that key access. The user name (`nimda`), locale and timezone were hard-coded. Secrets were split between plaintext files in `/etc/nixos/secrets` and optional sops. The stateless role had an empty root password.

## Decision

The repository holds no personal data. The installer collects the user name, password, locale, timezone and whether SSH password login is allowed, and writes them to the state file (all but the password) or to the system (password hash). SSH public keys are added later through `user.sshKeys`. Password SSH login is off unless `vexos.ssh.passwordLogin` turns it on for the machine. Root is locked on every role, including ephemeral; administration goes through the user's sudo.

Secrets go through sops-nix only (`inputs.sops-nix`), keyed from each host's ed25519 SSH host key with age. The encrypted file is `secrets.yaml` next to `vexos.json` on the machine, never in this repository. There are no plaintext secret files: options that take a secret file get `config.sops.secrets.<name>.path`.

A setting that names a secret file (`notify.tokenFile`, a CIFS share's `credentialsFile`) holds a path on the machine, never the secret. The supported way is a sops secret: add its value to `secrets.yaml`, declare it in `local.nix` with `sops.secrets.<name> = { };`, and set the path to `/run/secrets/<name>` (root only, mode 0400).

```nix
# /etc/nixos/local.nix
{
  sops.secrets.ntfy-token = { };
}
```

```sh
sudo vexctl set notify.tokenFile /run/secrets/ntfy-token --rebuild
```

A file the machine's owner keeps elsewhere at runtime, such as under `/var/lib/vexos/`, is also permitted. Refused, by `vexctl` and by evaluation: a relative path, a path with `//`, `.` or `..` parts or a trailing slash, and anything under `/etc/nixos` or `/nix/store`, because a flake directory that is not a git tree is copied into the world-readable store. The check reads the path as written: it cannot see a symlink that leads into the store (a file from `environment.etc`), or a flake kept somewhere other than `/etc/nixos`. Keep plaintext out of both.

Tailscale is a setting, off by default; the owner's machines turn it on in their state files.

## Consequences

- Installing VexOS grants no one access but the person installing it.
- With mutable users, NixOS sets root's locked password only when the account is created. The installer must therefore run `nixos-install --no-root-passwd`, and machines move to VexOS by reinstalling, never by switching an existing system over.
- Each host needs its sops keys set up before its first secret. `vexctl` handles that at install.
- The existing plaintext secrets on current servers are moved into sops at cutover.
- A state file that names a secret file inside `/etc/nixos` or the store does not build, and `vexctl` refuses any edit that leaves it there. To move it, in this order, before any rebuild: put the content into `secrets.yaml` as above, or move the file to `/var/lib/vexos/` (owned by root, mode 0400); delete the old file from the flake directory; then point the setting at the new path with `vexctl set notify.tokenFile <path>`, or `vexctl remote-storage attach` on the same mount point. Each edit must leave the whole file valid, so where more than one path is wrong (two settings, or two shares), correct them all in `vexos.json` by hand and run `vexctl validate`. Treat a secret that sat in a flake directory without git as exposed to local users, and replace it.

## Enforced by

Enforced. `scripts/ci/lint.sh` fails on a secret-file option (`passwordFile`, `environmentFile`, `keyFile` and similar) set to a literal path, and on any mention of the old plaintext secrets directory; `scripts/ci/test-lints.sh` checks it rejects `tests/lint/plaintext-secret-dir` and `tests/lint/plaintext-secret-path`, and accepts `tests/lint/sops-secret-ok`. The `secretFile` option type (`core/options.nix`) and the schema generated from it refuse the paths above; `tests/schema-invalid/`, `vexctl`'s tests and the `secret-path-*` checks cover them. The `vm-secrets` test decrypts sops secrets on a booted system, sends a notification with a token and mounts a CIFS share with a credentials file from `/run/secrets`, and fails when either value is in a store path of the system in plain text. The desktop, HTPC and both server VM configurations share the checks in `tests/vm/common.py`. They remove the test harness's empty root password and verify that root is locked, no account has an empty password, no authorized keys ship with the system, SSH rejects password and root login, the configured locale and time zone apply, and only SSH listens on TCP beyond loopback. A second desktop node and the installed disks explicitly enable SSH password login and verify that root login stays off.
