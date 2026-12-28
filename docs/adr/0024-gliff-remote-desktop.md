# 0024. gliff remote desktop

Status: accepted

## Context

vexos-nix replaced Sunshine and Moonlight with gliff, a remote desktop that needs only SSH, and kept it on by default (`docs/parity.md` §5, §10). gliff is a VictoryTek project: not in nixpkgs, built from source by its flake, which exports a NixOS module (`programs.gliff`). The VPN items in the same parity row are not part of this record; they get their own decision when they return.

## Decision

This adds a service category: remote access, and one flake input, `inputs.gliff`, which follows this flake's `nixpkgs`.

- `vexos.gliff.enable` is a bool in `core/options.nix`, on by default. It acts only on a machine with `display` on, because gliff mirrors a logged-in desktop session; a headless machine installs nothing.
- `mkVexosSystem` imports the input's NixOS module, so `template/flake.nix` stays free of inputs (ADR 0002). `core/gliff.nix` sets `programs.gliff.enable` from the option.
- gliff opens no port. The viewer connects over SSH, so it relies on the SSH server and its login ([ADR 0022](0022-network-settings.md)).
- A connecting SSH user gets a locked screen unlocked only where SSH login is key-only. `core/gliff.nix` sets the module's `programs.gliff.unlockLockedScreen` off when `vexos.ssh.passwordLogin` is on: a guessed or leaked SSH password should not be enough for gliff to open a locked desktop. gliff stays installed, and the screen's own password unlocks it. This stops the automatic unlock only; it is no barrier against someone who already has a shell as the user.
- A `local.nix` that lets sshd accept passwords directly (`PasswordAuthentication` or `KbdInteractiveAuthentication`) fails the build until it uses the VexOS setting or turns the unlock off. The unlock flag cannot follow those options: gliff's module sets sshd options from it, so Nix would recurse. Passwords allowed only in a `Match` block or `extraConfig` are not detected.
- It is a setting, not a catalog service ([ADR 0017](0017-service-catalog.md)): it is on by default and never offered by `vex services`.

## Consequences

- Every desktop build compiles gliff from source until a binary cache holds it.
- Turning it off removes the package and the SSH keep-alive setting it adds; the graphics stack the module enables stays, as the desktop needs it anyway.
- With key-only SSH (the default), an SSH login to this machine is enough to take over a locked session. The key is the control.
- With the unlock off, the module also adds no SSH keep-alive: there is no screen to lock again.

## Enforced by

Fixtures `desktop-qemu` (default on) and `desktop-no-gliff` (off) must evaluate, via `scripts/ci/eval-systems.sh`; the `vm-desktop` test checks that `gliff-server` is installed. The `gliff-unlock-*` checks (`lib/default.nix`) evaluate the unlock policy with password login on and off, direct sshd overrides, gliff off, gliff installed by `local.nix` and display off; `vm-desktop` reads the setting from an SSH session with and without password login. `scripts/ci/lint.sh` requires this record to name `inputs.gliff`; `scripts/ci/check-schema.sh` and `check-option-docs.sh` keep the schema and option docs equal to the declaration.
