# 0023. GNOME desktop baseline in core, role settings in profiles

Status: accepted

## Context

vexos-nix split GNOME across `gnome.nix`, `gnome-desktop.nix`, a DE switch (`desktop-environment.nix`), `desktop-common.nix`, `audio.nix` and home-manager files. COSMIC and Hyprland multiplied the testing for desktops nobody used ([ADR 0006](0006-one-choice-per-category.md)). The system dconf profile already carried most settings, because GNOME reads it before home-manager activates.

## Decision

This adds no role, flake input or service category; GNOME is the one desktop.

- `core/gnome.nix`, `core/desktop-common.nix` and `core/audio.nix` apply when `vexos.display` is on: GDM, the shared theme, wallpaper and extension set, fonts, CUPS, Bluetooth with Blueman, OpenVPN import, Wayland hints for Electron, portals, and PipeWire at quantum 64 and 48 kHz with Bluetooth codecs and rtkit.
- Settings are written to the system dconf profile (`programs.dconf.profiles.user`). home-manager is not a flake input.
- The extension set is ten always-on extensions plus the Tailscale indicator when `vexos.tailscale.enable` is on. Each UUID comes from its package, so a package and its enablement cannot drift apart.
- Per-role accent, dock and favourites live in `profiles/<role>/gnome.nix`, which adds a dconf database.
- The desktop role binds `Super+\` to GNOME's mic-mute action and mutes each input the first time it appears in a session, with a WirePlumber script ([microphone](../microphone.md)). A one-shot at login misses inputs that arrive later.
- JACK runs through `pw-jack`; the deprecated global `jack.enable` shim is off.
- Not carried over: the desktop-environment option, COSMIC, Hyprland, Noctalia, DankMaterialShell, GNOME VRR, and auto-login (a login prompt is the default; the installer's user has a password). Flatpak apps, app folders and favourites for features that do not exist yet come with those features.

## Consequences

- One declared GNOME; a role changes it by adding a dconf database, not by forking modules.
- Machines with `display` false skip all of it.

## Enforced by

Fixture `desktop-qemu` built by `scripts/ci/eval-systems.sh`; the desktop VM test checks the extension list, accent, dock, PipeWire quantum, Bluetooth, CUPS and fonts.
