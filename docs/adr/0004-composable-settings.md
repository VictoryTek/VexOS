# 0004. Composable settings instead of an output matrix

Status: proposed

## Context

vexos-nix had one flake output per role and GPU: 6 roles times 5 GPU options gave 30 outputs, built from 24 near-identical files in `hosts/`. "vm" was listed as a GPU although it is a platform, the NVIDIA 580 legacy driver was a separate set of outputs, and headless servers were a separate role with their own GPU modules. What actually varies between machines is a few independent settings.

## Decision

A machine is described by independent settings in its state file:

- `role`: desktop, htpc, server or ephemeral (see `GLOSSARY.md`). Exactly one. Each role lives in its own directory: `profiles/desktop/`, `profiles/htpc/`, `profiles/server/`, `profiles/ephemeral/`.
- `gpu`: amd, nvidia, intel or none.
- `nvidia.branch`: the driver branch, including the legacy 580 branch.
- `platform`: metal or qemu.
- `display`: whether a server has a desktop session. Desktop, htpc and ephemeral always do.
- `kernel`: latest or lts. Each role sets a default; more values can be added later.
- `bootloader`: limine (the default, UEFI and BIOS) or grub (BIOS fallback).

Every option is declared in one module that every system imports. Implementations stay in separate modules and act only on these options.

## Consequences

- One system per machine, built from its settings, instead of a name picked from a list.
- A new GPU or platform is one value, not a new column of outputs.
- CI cannot build every combination, so it builds a chosen set (one per role, plus the GPU and platform values on the desktop role) and the VM tests cover the rest.

## Enforced by

Enforced. The schema and the option types reject unknown values (`scripts/ci/check-schema.sh`). CI evaluates the `desktop-qemu` and `desktop-metal` fixtures. Each new role, GPU or platform value adds a fixture in `tests/fixtures/` that sets it explicitly. Enforced by `scripts/ci/check-fixtures.sh`.
