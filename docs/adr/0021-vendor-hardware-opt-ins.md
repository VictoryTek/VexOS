# 0021. Vendor hardware support as opt-in `hardware.*` settings in core

Status: accepted

## Context

vexos-nix imported the ASUS ROG/TUF module in every configuration and the Razer module on desktops, and turned Razer off for VM guests with an override elsewhere. Both serve only machines that have the devices. Neither adds a role, a flake input or a service category ([ADR 0006](0006-one-choice-per-category.md)).

## Decision

- `vexos.hardware.<vendor>.*` holds vendor-specific support. Every setting defaults to off, so a machine that does not set it builds as before.
- `hardware.asus.enable` turns on asusd, supergfxd, power-profiles-daemon, asusctl, Aura and keyboard lighting; `hardware.asus.batteryChargeLimit` (20 to 100, default 100) caps the charge. Enabling it on `platform = qemu` fails evaluation.
- `hardware.razer.enable` turns on OpenRazer for the primary user and Polychromatic.
- The modules live in `core/hardware/`, one per vendor. Each acts only when its setting is on, as the GPU modules do ([ADR 0019-gpu-modules](0019-gpu-modules.md)), so every role can use them.

## Consequences

- A migrated desktop that had Razer on by default needs `hardware.razer.enable` set by the migration ([ADR 0020](0020-migration-from-vexos-nix.md)).
- Real devices are not available to tests; fixtures check that each setting evaluates and builds.

## Enforced by

The `desktop-asus` and `desktop-razer` fixtures, built by `scripts/ci/eval-systems.sh`; `scripts/ci/check-schema.sh` rejects out-of-range `batteryChargeLimit` (`tests/schema-invalid/bad-asus-charge-limit.json`).
