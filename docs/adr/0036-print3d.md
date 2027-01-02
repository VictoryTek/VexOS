# 0036. 3D printing as one setting

Status: accepted

## Context

vexos-nix had a 3D printing feature toggle that added Blender, OrcaSlicer and SolidCraft, all as Flatpaks (`docs/parity.md` §7). This adds no role, flake input or service category.

## Decision

- `vexos.print3d.enable`, off by default, on any role. `vex print3d-enable` and `vex print3d-disable` set it.
- It declares Blender and OrcaSlicer from Flathub and the pinned SolidCraft bundle (`pkgs/craft-apps`) through the Flatpak setup of [ADR 0025](0025-declarative-flatpak.md), and files the three in the Graphics app folder.
- It needs `display` and `flatpak.enable` on, and is refused otherwise: with either off it would install nothing.
- Not carried over: the removal of SolidCraft's app ID from before 0.25.

## Consequences

- A machine downloads the applications on the first activation, not at build time, except the SolidCraft bundle.
- Blender and OrcaSlicer follow Flathub, not the nixpkgs pin.
- Turning the setting off uninstalls the three applications while `flatpak.enable` stays on; turning both off in one rebuild leaves them installed.

## Enforced by

The `print3d-*` checks evaluate it on and off, the `invalid-state-print3d-*` checks and `scripts/ci/check-schema.sh` refuse it without a display or Flatpak, the `craft-apps` check builds the SolidCraft bundle, and the `desktop-print3d` fixture is a desktop with it. No test installs or opens the applications.
