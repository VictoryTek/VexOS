# 0027. HTPC role

Status: accepted

## Context

vexos-nix's HTPC role turns the GNOME session into a living-room media box: the VexTheater launcher full screen, a Fire TV or HDMI-CEC remote, quiet background jobs (`docs/parity.md` §2). VexTheater is a VictoryTek project: not in nixpkgs, built from source by its flake, which exports a NixOS module (`programs.vextheater`).

## Decision

This adds a role, `profiles/htpc/`, and one flake input, `inputs.vextheater`, which follows this flake's `nixpkgs`.

- `mkVexosSystem` imports the input's NixOS module for every role, so `template/flake.nix` stays free of inputs ([ADR 0002](0002-one-build-path.md)). Only `profiles/htpc/` enables it, as a systemd user service in the GNOME session. A launcher that crashes five times in a minute stops and leaves plain GNOME.
- The role always runs a display. It defaults `kernel` to `lts`, auto-logs in the primary user through GDM (a TV has no keyboard for a login prompt; [ADR 0023](0023-gnome-desktop-baseline.md) leaves auto-login to roles), uses an orange accent and its own dock favourites, and moves Nix garbage collection, store optimisation and `fstrim` to Monday 04:00 to 05:00 at idle priority. It turns off CUPS, the LocalSearch indexer and GNOME Software downloads.
- Two settings in the state file, both off by default and acted on only by this role: `htpc.cec.enable` (a CEC bridge service that turns remote key presses into key presses through ydotool) and `htpc.gamepadHomeButton` (the Guide button presses the home key).
- The home key is `XF86HomePage` plus F10 for a keyboard; both are GNOME custom shortcuts that run `vextheater --home`. The Fire TV remote (Bluetooth, vendor 0171, product 0427) is remapped through a udev hwdb rule: Back sends Escape, so web apps treat it as Back.
- The tiles are YouTube, YouTube TV, Apple TV (Brave kiosk windows with their own profiles), Plex HTPC, Twitch (VacuumStream, a Flatpak bundle pinned by hash), a Browser, Desktop Mode and a Power submenu. Further tiles come from `local.nix` through `programs.vextheater.settings`.
- The home key and tiles are fixed; the launcher cannot be turned off by a setting, and the Twitch tile appears only with `vexos.flatpak.enable` on.
- Not carried over: the FreeTube and Video Downloader Flatpaks, Plex Desktop and Ghostty (Plex HTPC is the one Plex client), the `vexos.htpc.theater.*` options (`enable`, `apps`, `submenus`, `homeKey`, `extraHomeKeys`, `mkWebApp`), the Flex Launcher removed-option shims, the vexos-nix `features.nix` options, the Brave dock migration service, and the gaming, development, AI and virtualization imports, which have no VexOS counterpart yet.

## Consequences

- Every HTPC build compiles VexTheater from source until a binary cache holds it.
- Auto-login means the machine's physical console is open to anyone at the keyboard; the lock screen still applies after a lock, and SSH stays key-only ([ADR 0022](0022-network-settings.md)).

- GDM's Plymouth handoff is unreliable with auto-login: a shell that takes over 10 seconds to draw ends up behind a greeter. `core/gnome.nix` therefore quits Plymouth before GDM starts whenever auto-login is on, and the boot splash stays frozen until the shell draws, or on VT1 if GDM never starts (other VTs and SSH still work).

## Enforced by

Fixtures `htpc-qemu`, `htpc-cec` and `htpc-nvidia` (NVIDIA on metal, so both unfree allowances apply at once) evaluated by `scripts/ci/eval-systems.sh`; the `vm-htpc` test pauses a starting shell and checks that no greeter appears, waits for the primary user's active Wayland session and running VexTheater user service, then checks the launcher config, the home-key shortcut, the Fire TV hwdb rule, the CEC unit and the LTS kernel; `scripts/ci/lint.sh` requires this record to name `profiles/htpc/` and `inputs.vextheater` and checks the profile's disk layout; `check-schema.sh` and `check-option-docs.sh` keep the schema and option docs equal to the declaration.
