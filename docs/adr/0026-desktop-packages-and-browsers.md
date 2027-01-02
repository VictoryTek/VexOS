# 0026. Desktop packages, browsers and shell without home-manager

Status: accepted

## Context

vexos-nix set up Brave Origin, LibreWolf, the shell and the default browser through home-manager files and activation scripts (`docs/parity.md` §6). home-manager is not a flake input here ([ADR 0023](0023-gnome-desktop-baseline.md)). Brave Origin is not in nixpkgs.

## Decision

This adds no role, flake input or service category; it extends the desktop apps of [ADR 0025](0025-declarative-flatpak.md). All of it is system-level NixOS configuration, and everything past the CLI tools applies only to a machine with `display` on.

- `core/packages.nix`: the CLI tools on every machine; GUI packages and extras (GNOME Boxes, Popsicle, MarkText) with a display.
- `core/packages.nix` also installs `yt-dlp` with Node (`nodejs-slim`) as its JavaScript runtime in place of nixpkgs' Deno, enabled by a wrapper flag, and builds `mpv` on the same package. Neither needs the development feature, and no overlay changes `yt-dlp` for other packages. This build is not in `cache.nixos.org` ([ADR 0015](0015-no-hosted-binary-cache.md)), so each machine compiles it.
- `core/shell.nix`: shell aliases, direnv with nix-direnv, and git defaults, with no identity.
- `core/browsers.nix`: Brave Origin from `pkgs/brave-origin` (a pinned release binary), and LibreWolf. Both preinstall the same extensions through browser policies (`/etc/brave/policies/managed`, LibreWolf's `extraPolicies`) with `normal_installed`, so a user can disable them but not remove them (the vexos-nix per-user files allowed removal). Brave Origin is the default browser through `xdg.mime`. A user service clears a Brave profile lock left by another host name (`scripts/ci/allowlist.txt`).
- A weekly workflow bumps the Brave Origin pin through a pull request after building the package; `.github/workflows/merge-bumps.yml` merges it once CI passes.
- Not carried over: the vertical-tabs default for Brave (no policy sets it; seeding the profile needs an activation script), PhotoGIMP, and Tor Browser (it was for the stateless role, which does not exist here).

## Consequences

- Brave updates only when the pin moves. A bump merges with no human review once CI passes; a failing bump stays open.
- Extensions install on a browser's first start with network access.
- A user's own mime defaults override the system ones.

## Enforced by

`scripts/ci/eval-systems.sh` evaluates the desktop fixtures; the `brave-origin` check builds the package; the `vm-desktop` test checks the Brave policy, the default browser, the packages, the shell setup and `yt-dlp`'s runtime; `scripts/ci/lint.sh` requires an allowlist entry for the user service.
