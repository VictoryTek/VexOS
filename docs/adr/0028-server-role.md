# 0028. Server role

Status: accepted

## Context

vexos-nix had two server roles: a GNOME server and a headless server, each with its own GPU modules and files. [ADR 0004](0004-composable-settings.md) made `display` a setting, and [ADR 0019-gpu-modules](0019-gpu-modules.md) made the GPU modules follow it. `docs/parity.md` §2 merges the two roles into one.

## Decision

This adds a role, `profiles/server/`. No flake input and no service category is added: server services stay opt-in, one `vexos.services.<name>.enable` each ([ADR 0017](0017-service-catalog.md)), and the role turns none on.

- `display = true` (the default) gives the GNOME session of [ADR 0023](0023-gnome-desktop-baseline.md) with a yellow accent, a left autohide dock and Brave, LibreWolf, Files and Console as favourites.
- `display = false` gives a machine with no session. Core already drops, on that setting alone, GNOME and GDM, audio, Flatpak, the browsers and GUI packages, gliff, the boot splash, wallpapers and the display-only GPU settings. The role adds a large console font (`ter-v32n`, loaded in the initrd), because a KMS driver switches the console to the display's native resolution, where the default font is unreadable.
- Both modes default `kernel` to `lts` and run fail2ban on the SSH jail with a week-long recidive ban.
- Both modes run the audit daemon unless `audit.enable` is false. Kernel auditing is on with no rules loaded, as the NixOS module sets it, and an update turns it on without a reboot. Opting out on a running server stops the rules at once and the daemon at the next reboot, because its unit refuses a manual stop. The logs rotate at five files of 8 MiB.
- Both modes keep the two weeks of generations and journal that every role keeps.
- Unlike the desktop, htpc and ephemeral roles, the role accepts both values of `display`.
- Not carried over: forcing X11 off with `mkForce` (the installer never enables it), the home-manager files, and the vexos-nix `features.nix` imports that have no VexOS counterpart yet.

## Consequences

- The installer asks a server whether it runs a desktop session (default yes) and writes the answer as `display`; a headless server needs no step after installing. `vexctl set display <bool> --rebuild` changes it later.
- Switching `display` on an installed server changes packages and services but no data.

## Enforced by

Fixtures `server-gui`, `server-headless` and `server-headless-nvidia` built by `scripts/ci/eval-systems.sh`; the `gpu-display-*` checks in `lib/default.nix` evaluate the server role with `display` on and off; the `vm-server` test boots both modes and checks for a live GNOME greeter on the GUI server and no graphical session on the headless server. It also checks the console font, fail2ban, auditd (also switched on by an update), the garbage-collection window and the LTS kernel; `scripts/ci/lint.sh` requires this record to name `profiles/server/` and checks the profile's disk layout; `check-schema.sh`, `check-option-docs.sh` and `check-fixtures.sh` keep the schema, option docs and fixtures in step.
