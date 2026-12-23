# 0019. Limine boots every machine, GRUB is the BIOS fallback

Status: proposed

## Context

vexos-nix shipped systemd-boot, GRUB and Limine, picked by a side-file. Limine handles UEFI and BIOS from one module, and some machines already boot with it. Other operating systems on other disks showed up only in the firmware boot menu, and only when a service registered them.

## Decision

`vexos.boot.loader` is `limine` (the default) or `grub`. Limine serves UEFI (`efiSupport`) and BIOS (`biosSupport`, installed to `vexos.boot.device`). GRUB is offered only when `vexos.boot.firmware` is `bios`; evaluation fails otherwise. systemd-boot is not offered; an assertion fails evaluation when it is enabled.

On UEFI, `core/boot-discovery.nix` runs the one-shot service `vexos-boot-discovery` once per boot. It scans the other disks' EFI System Partitions for Windows, other Linux distributions and systemd-boot, registers each with `efibootmgr` so the firmware boot menu lists it, and under Limine writes matching entries into a generated block of Limine's config. It does nothing when no other ESP exists. A rebuild rewrites Limine's config, so a path unit reruns the service when `limine/limine.conf` changes. Under Limine the config is left alone when `boot.loader.limine.enrollConfig` is on, because editing it would fail the enrolled hash. The service is on the allowlist of ADR 0005: no declarative option lists the operating systems on other disks.

## Consequences

- One loader to test on UEFI, and one fallback on BIOS.
- Other disks' entries appear without per-machine settings.
- The scan runs as root and mounts foreign partitions read-only.

## Enforced by

Evaluation: the assertions in `core/boot.nix`, the fixtures `desktop-qemu` (UEFI, Limine), `desktop-bios-limine` (BIOS, Limine) and `desktop-metal` (BIOS, GRUB), and `tests/schema-invalid/grub-on-uefi.json`. `scripts/ci/lint.sh` enforces the allowlist entry. The `vm-desktop` test checks the discovery service runs (the VM has no other disks, so only the nothing-found path runs). The scan itself is untested.
