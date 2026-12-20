# 0018. One installer: `vexctl install`, disko for the disk

Status: proposed

## Context

vexos-nix installed through `scripts/install.sh`, `scripts/bare-metal-install.sh` and four helper scripts, about 2k lines of bash. They hard-coded the user `nimda`, the locale and the time zone, wrote Nix side-files with regular expressions, and kept the owner's SSH key in every install. Their unattended mode and their resume of an interrupted install were the parts people relied on.

## Decision

`vexctl install` is the installer, and `scripts/install.sh` is a short bootstrap: it finds the newest release tag and runs that release's `installer` package (`nix run github:VictoryTek/VexOS/<tag>#installer`). The package is `vexctl` with the tools it runs (`disko`, `nixos-install`, `mkpasswd`) and the release's `profiles/` and wrapper flake. Disk partitioning uses the `disko` package from `inputs.nixpkgs`, not a flake input: the installer runs the `disko` command on a layout file, and installed systems never import the disko module, because `nixos-generate-config` writes their `fileSystems` after the disk is mounted.

Two modes, chosen by what the machine is:

- **Live ISO.** The installer partitions the chosen disk with the role's layout (`profiles/<role>/disk-layout.nix`, a disko configuration that takes the disk as `disk`), generates the hardware configuration, writes `vexos.json` and the wrapper flake, runs `nixos-install --no-root-passwd`, and sets the user's password from a hash.
- **Installed NixOS.** The installer keeps `hardware-configuration.nix`, moves the other files of `/etc/nixos` to `/etc/nixos.pre-vexos-<time>`, writes the same two files, rebuilds like `vexctl rebuild`, sets the password, and runs `passwd -l root`. NixOS applies a locked root password only when the account is created (ADR 0007), so the existing system's root is locked explicitly.

Every answer has a flag, falls back to `VEXOS_ANSWER_<NAME>`, and otherwise is asked on the terminal. With `--yes` nothing is asked: an answer without a default fails the run and names its flag. The answers are role, disk (ISO only), host name, user, password, locale (`en_US.UTF-8`), time zone (the running system's, else UTC), boot loader (`limine`), platform (detected), whether SSH password login is allowed (no) and whether to reboot (no). The password reaches the installer as a crypt hash, from `--password-hash`, the environment or a prompt that hashes it with `mkpasswd`; it is never a flag value in plain text, and neither it nor its hash is written to `vexos.json`. SSH keys are not asked: they are added later through `user.sshKeys`. The firmware (UEFI or BIOS) is detected. The state file is checked against the schema before the first change.

An interrupted live-ISO install resumes: when the chosen disk holds disko's labelled ESP (vfat) and root (btrfs) partitions, the installer mounts them instead of reformatting, and keeps what an earlier attempt already downloaded into `/nix`. A resumed install for another role than the one on the disk is refused. `--wipe` forces a reformat. An installed-NixOS run is repeatable on its own: it rewrites the two files and rebuilds.

Every role has a layout. The desktop layout is one GPT disk that boots on UEFI and BIOS: a 1M BIOS boot partition, a 1G ESP at `/boot`, and one btrfs partition with the subvolumes `@` (`/`), `@home` and `@nix`.

## Consequences

- The installer, the state file and the schema share one definition of every setting, and a bad answer fails before any disk is touched.
- No new flake input and no schema change; the installer follows each release.
- Resume looks at partition labels and file systems, not at subvolumes: a layout that is only partly there fails at `disko --mode mount` with its message, and `--wipe` fixes it.
- A new role needs a layout, and its VM test installs it.

## Enforced by

Partly enforced. `scripts/ci/lint.sh` fails when a role has no `disk-layout.nix`, and `scripts/ci/test-lints.sh` checks it rejects `tests/lint/layout-missing`. `vexctl`'s tests check the answer rules, the resume decision, the state it writes against the schema, and the commands it would run in both modes (`install --dry-run --json`, validated against `vexctl/output.schema.json`). Not yet enforced: the end-to-end installer VM test and the upgrade test (ADR 0009), which land next.
