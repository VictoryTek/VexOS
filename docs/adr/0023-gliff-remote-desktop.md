# 0023. gliff remote desktop

Status: accepted

## Context

vexos-nix replaced Sunshine and Moonlight with gliff, a remote desktop that needs only SSH, and kept it on by default (`docs/parity.md` §5, §10). gliff is a VictoryTek project: not in nixpkgs, built from source by its flake, which exports a NixOS module (`programs.gliff`). The VPN items in the same parity row are not part of this record; they get their own decision when they return.

## Decision

This adds a service category: remote access, and one flake input, `inputs.gliff`, which follows this flake's `nixpkgs`.

- `vexos.gliff.enable` is a bool in `core/options.nix`, on by default. It acts only on a machine with `display` on, because gliff mirrors a logged-in desktop session; a headless machine installs nothing.
- `mkVexosSystem` imports the input's NixOS module, so `template/flake.nix` stays free of inputs (ADR 0002). `core/gliff.nix` sets `programs.gliff.enable` from the option.
- gliff opens no port. The viewer connects over SSH, so it relies on the SSH server and its key-only login ([ADR 0022](0022-network-settings.md)).
- It is a setting, not a catalog service ([ADR 0017](0017-service-catalog.md)): it is on by default and never offered by `vex services`.

## Consequences

- Every desktop build compiles gliff from source until a binary cache holds it.
- Turning it off removes the package and the SSH keep-alive setting it adds; the graphics stack the module enables stays, as the desktop needs it anyway.
- A locked screen is unlocked for the SSH user who connects (the module's default), so an SSH login to this machine is enough to take over the session. SSH is key-only ([ADR 0022](0022-network-settings.md)), which is the control; the module's `unlockLockedScreen` is not exposed.

## Enforced by

Fixtures `desktop-qemu` (default on) and `desktop-no-gliff` (off) must evaluate, via `scripts/ci/eval-systems.sh`; the `vm-desktop` test checks that `gliff-server` is installed. Nothing yet checks that the off case omits the package; `scripts/ci/lint.sh` requires this record to name `inputs.gliff`; `scripts/ci/check-schema.sh` and `check-option-docs.sh` keep the schema and option docs equal to the declaration.
