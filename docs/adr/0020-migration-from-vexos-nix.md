# 0020. Migration from vexos-nix: a one-time import, in place where the role allows

Status: proposed. The installer creates fresh state from answers. The import, report and rollback rehearsal are pending [#61](https://github.com/VictoryTek/VexOS/issues/61). See the [migration inventory](../parity.md#migration-inputs) for additional wrapper inputs and open questions.

## Context

Machines running vexos-nix move to VexOS. ADR 0018's installed-NixOS mode converts a machine in place, but it writes a fresh `vexos.json` from answers and ignores the old state. That state is twelve Nix side-files in `/etc/nixos` (`features.nix`, `server-services.nix`, `hostname.nix`, `bootloader.nix`, `host.nix`, `vm-platform.nix`, `user-override.nix`, `stateless-user-override.nix`, `kernel-install-override.nix`, `storage-pool.nix`, `storage-remote.nix`, `zfs-pools.nix`), plus plaintext secrets under `/etc/nixos/secrets/`. A person would re-enter every feature, service and host setting by hand, and the user data and secrets have no plan at all.

Two things in the old system make a careless in-place move unsafe. Its `system.stateVersion` is `25.11` in every role, while a VexOS install records the current release (`26.11`); NixOS uses the value to keep data layouts of services such as databases, so a machine that has run for months must keep its own. And the vexos-nix boot loader is systemd-boot where VexOS uses Limine on UEFI (parity list, section 3), so the move changes how the machine boots.

## Decision

Migration is a one-time, one-way import. After it, VexOS never reads a vexos-nix side-file again, so evaluation stays pure (ADR 0003).

**Paths per role.**

- Desktop, HTPC, server and headless server (which becomes server with `display = false`) migrate in place with `vexctl install` in its installed-NixOS mode (ADR 0018).
- Stateless does not migrate in place. It is a reinstall as the Ephemeral role (parity list, section 1): the user backs up what they keep, and the live-ISO mode installs the machine.
- Vanilla has no path; a plain NixOS install is its replacement.

**The import.** In installed-NixOS mode the installer reads the old side-files and builds `vexos.json` from them, then asks only for what they do not hold. Each side-file is evaluated with `nix-instantiate --eval --strict --json`, never parsed with regular expressions. A file that is not a plain attribute set is reported, not guessed at. A mapping table in `vexctl` turns each old setting into a `vexos.*` setting (role and GPU from the host the machine was built as, features and services by name, host name, boot loader, platform, kernel, user overrides, storage). `local.nix`, the free-form escape hatch, is copied over unchanged.

**The report.** The run ends with a list of every old setting and what happened to it: mapped, dropped on purpose (a **Drop** row of `docs/parity.md`) or unmapped. It is part of the `--json` output. An unmapped setting stops an unattended run (`--yes`) unless the flag `--ignore-unmapped` is given, and is listed either way.

**State version.** The installer records the old system's `system.stateVersion`, not the release it installs. It refuses to continue when it cannot read the old value. A fresh install is unchanged. ADR 0018's installed-NixOS mode follows this rule.

**Data and secrets.** The import deletes nothing under `/home`, `/var` or `/etc` beyond the move ADR 0018 already describes. Flatpaks and dotfiles stay; the declarative sets of VexOS take over from the next rebuild and do not prune what they do not declare. Plaintext secrets are not copied into the new tree, the state file or the Nix store (ADR 0007): they stay in `/etc/nixos.pre-vexos-<time>/secrets/`, the report names them, and the user enters them again with the secrets recipe, which stores them under sops. The user deletes the backup directory once the machine is verified.

**Rollback.** Before the first change the installer prints how to go back. The previous generations of the old system stay in the boot menu, because NixOS lists every generation in the new loader. To return, boot an old generation and move `/etc/nixos.pre-vexos-<time>` back over `/etc/nixos`. The VM test below covers the rollback.

**Order.** One machine goes first: a VM or a spare, then the first real machine, tracked in the cutover issue (#42). Hosts after that follow release tags (ADR 0013). vexos-nix gets no new features during the move.

**Rejected.**

- Reinstall only: loses the user's data and state on every machine and wastes the in-place path ADR 0018 already has.
- Keeping the side-files readable in VexOS: brings back the impure `pathExists` evaluation and the Nix-editing bash ADR 0003 and 0005 removed.
- A general translator from any NixOS module to `vexos.*`: unbounded work for a machine set of one owner; the report covers what the table does not.

## Consequences

- Moving a machine is one command and a report to read, not a manual rebuild of its settings.
- The mapping table is a maintained artefact: a new side-file shape or option in vexos-nix needs a row, until vexos-nix is retired. It is deleted with the import once the last machine has moved.
- A settings gap shows up in the report rather than as a silent change in behaviour.
- The boot loader changes on the first rebuild; the VM test is the guard for that.
- Secrets need a manual step.
- Mutable-user effects described in ADR 0018 apply: accounts the old configuration declared and VexOS does not are removed at activation.

## Enforced by

Not yet enforced; issue #61 tracks the checks. Planned: `vexctl` tests that run the import on recorded vexos-nix side-files (`vexctl/tests/vexos-nix/<case>/{in/*.nix,out.json,report.json}`) and check the state file against the schema and the report against `vexctl/output.schema.json`; a test that the state version comes from the old system; and a VM test that builds a vexos-nix machine, runs the migration, checks the state file and the report, and boots both the new system and the old generation.
