# 0018. One installer: `vexctl install`, disko for the disk

Status: proposed

## Context

vexos-nix installed through `scripts/install.sh`, `scripts/bare-metal-install.sh` and four helper scripts, about 2k lines of bash. They hard-coded the user `nimda`, the locale and the time zone, wrote Nix side-files with regular expressions, and kept the owner's SSH key in every install. Their unattended mode and their resume of an interrupted install were the parts people relied on.

## Decision

`vexctl install` is the installer, and `scripts/install.sh` is a short bootstrap: it finds the newest release tag and runs that release's `installer` package (`nix run github:VictoryTek/VexOS/<tag>#installer`). The package is `vexctl` with the tools it runs (`disko`, `nixos-install`, `mkpasswd`) and the release's source, for its `profiles/`, the layouts they import from `core/`, and the wrapper flake. Disk partitioning uses the `disko` package from `inputs.nixpkgs`, not a flake input: the installer runs the `disko` command on a layout file, and installed systems never import the disko module, because `nixos-generate-config` writes their `fileSystems` after the disk is mounted.

Two modes. The live-ISO mode is chosen only on positively identified NixOS installation media (ISO or netboot): `/etc/NIXOS` exists, `/` is in memory (tmpfs, overlay, squashfs or ramfs), `/nix/.ro-store` is squashfs and `/etc/os-release` says `VARIANT_ID=installer`. A root in memory alone is not enough, since installed systems can have one. Every other machine gets the installed-NixOS mode, which never formats a disk; `--mode iso` there is refused unless it is a `--dry-run`.

Before disko runs, whatever the flags, the disk is inspected. The installer refuses when `lsblk` fails or its output is not understood, when the target is not a whole disk, when anything on it is mounted outside the install root or used as swap, and when the kernel reports it busy (an exclusive open, which also catches members of arrays, pools and volumes).

- **Live ISO.** The installer partitions the chosen disk with the role's layout (`profiles/<role>/disk-layout.nix`, a disko configuration that takes the disk as `disk`), generates the hardware configuration, writes `vexos.json` and the wrapper flake, runs `nixos-install --no-root-passwd`, and sets the user's password from a hash.
- **Installed NixOS.** The installer needs `/etc/nixos/hardware-configuration.nix` and refuses a machine that already has `vexos.json`. It keeps the hardware configuration, moves everything else in `/etc/nixos` (files and directories, a `.git` included) to `/etc/nixos.pre-vexos-<time>` and puts it back, with the new files removed, when writing them or building the system fails before the system changed (the run can then be repeated), writes the same two files, rebuilds like `vexctl rebuild`, creates the user when the rebuild only takes effect at the next boot and so has not yet, sets the password, and runs `passwd -l root`. NixOS applies a locked root password only when the account is created (ADR 0007), so the existing system's root is locked explicitly.

Every answer has a flag, falls back to `VEXOS_ANSWER_<NAME>`, and otherwise is asked on the terminal. With `--yes` nothing is asked: an answer without a default fails the run and names its flag. The answers are role, disk (ISO only), host name, user, password, locale (`en_US.UTF-8`), time zone (the running system's, else UTC), boot loader (`limine`), platform (detected), whether SSH password login is allowed (no), whether a server runs a desktop session (yes; asked only for the server role, written to the state file as `display`; the flag is refused for any other role, and the environment variable is ignored there) and whether to reboot (no). The password reaches the installer as a crypt hash (a value that does not start with `$` is refused), from `--password-hash`, the environment or a prompt that hashes it with `mkpasswd`; it is never a flag value in plain text, and neither it nor its hash is written to `vexos.json`. SSH keys are not asked: they are added later through `user.sshKeys`. The firmware (UEFI or BIOS) is detected. On BIOS the boot loader goes on the install disk (live ISO) or on the disk named by `--boot-device` (installed system), recorded in `boot.device` by its `/dev/disk/by-id` name. The state file is checked against the schema before the first change.

An interrupted live-ISO install resumes. Formatting writes `/etc/vexos-install-incomplete` on the new system and the last install step removes it. When the chosen disk holds disko's labelled ESP (vfat) and root (btrfs) partitions, the installer mounts them; with the marker it goes on without reformatting and keeps what an earlier attempt already downloaded into `/nix`. Without the marker the disk holds a finished install, or a layout the installer did not make, and the run is refused, interactive or not. A resumed install for another role than the one on the disk is refused. Erasing either takes `--wipe` (or `VEXOS_ANSWER_WIPE=yes`), the explicit decision for destructive reuse. An installed-NixOS run is not repeated on a machine that has become a VexOS host; `vexctl set`, `update` and `rebuild` change such a machine.

Every role has a layout. Roles that share one keep it in `core/disk-layouts/` and import it from their own `disk-layout.nix`, so the installer package ships the whole source, not only `profiles/`. The standard layout, used by the desktop, htpc and server roles, is one GPT disk that boots on UEFI and BIOS: a 1M BIOS boot partition, a 1G ESP at `/boot`, and one btrfs partition with the subvolumes `@` (`/`), `@home` and `@nix`.

## Consequences

- The installer, the state file and the schema share one definition of every setting, and a bad answer fails before any disk is touched.
- No new flake input and no schema change; the installer follows each release.
- With mutable users, accounts the old configuration declared and the VexOS one does not are removed when the new system activates; the installer does not carry them over.
- Resume looks at partition labels, file systems and the marker, not at subvolumes: a layout that is only partly there fails at `disko --mode mount` with its message, and `--wipe` fixes it.
- An attempt interrupted during formatting, before the marker is written, also needs `--wipe`.
- A new role needs a layout, and its VM test installs it.

## Enforced by

Partly enforced. `scripts/ci/lint.sh` fails when a role has no `disk-layout.nix`, and `scripts/ci/test-lints.sh` checks it rejects `tests/lint/layout-missing`. `vexctl`'s tests check the answer rules, the live-media and disk checks, the resume decision, the state it writes against the schema, and the commands it would run in both modes (`install --dry-run --json`, validated against `vexctl/output.schema.json`).

`tests/vm/installer.nix` runs the packaged `vexos-install` offline for desktop, HTPC and headless server (`--display no`), each on its own disposable disk. Each run first checks that an installed system with its root in memory is refused. The server run interrupts installation after formatting and checks that a file survives the resume, that the finished install and a disk mounted elsewhere are refused, and that `--wipe` reformats. Each run checks the state file, the user's hash, the locked root and the mounted layout, then boots the installed disk and verifies the security settings and expected graphical or headless state.

The installer VM keeps its root in memory, sets the installer variant and mounts a squashfs at `/nix/.ro-store`, so the real detection runs. It bind-mounts an offline copy of the wrapper flake pointing at the checkout and a `nixos-generate-config` stub that writes the fixed hardware file and test instrumentation. It restores the real generator to inspect the disk layout. The boot loader uses the fallback path because the test machine keeps no firmware variables. The upgrade test is in ADR 0009.
