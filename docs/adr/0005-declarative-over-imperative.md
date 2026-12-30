# 0005. Declarative configuration over imperative fix-ups

Status: accepted. The home-manager clause is superseded by [0023](0023-gnome-desktop-baseline.md) and [0026](0026-desktop-packages-and-browsers.md). GNOME, browsers and shell settings use system configuration.

## Context

vexos-nix installed Flatpak apps with hand-rolled systemd one-shot services, stamp-file hashes and a banned-apps list. It ran 16 activation scripts, and carried cleanup code for switching roles in place: orphaned PhotoGIMP files, stale dconf locks, Flatpaks excluded on stateless. Each imperative step is state that NixOS does not track, and many of the 465 fix commits came from it.

## Decision

VexOS uses declarative tools wherever one exists: disko for disk layout on every role, nix-flatpak for Flatpak apps, and home-manager for user configuration.

Changing a machine's role means reinstalling it, or starting from a clean user profile. VexOS has no in-place role switching and no cleanup code for it.

Activation scripts, stamp files and one-shot services are allowed only on an allowlist. Each entry has a comment saying why no declarative option works. `lib.mkForce` is capped at a fixed count.

## Consequences

- Most of what a machine runs can be read from its configuration.
- Role changes cost a reinstall. That is acceptable for a handful of personal machines, and far cheaper than maintaining switch-cleanup code.
- When nixpkgs lacks a declarative option, adding to the allowlist takes a justification, so the imperative surface grows only on purpose.

## Enforced by

`scripts/ci/lint.sh` (CI static job): it fails on an activation script, `home.activation` entry or one-shot service in a file not listed in `scripts/ci/allowlist.txt`, and on more `mkForce` uses than `scripts/ci/mkforce-cap` allows. `scripts/ci/test-lints.sh` proves both rules reject the broken trees in `tests/lint/`. Stamp files are not detected; review catches them.
