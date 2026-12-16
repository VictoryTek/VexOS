# 0005. Declarative configuration over imperative fix-ups

Status: proposed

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

Not yet enforced. Lands with the skeleton (step 3): a lint step that fails on an activation script, stamp file or one-shot service missing from the allowlist, and on a `mkForce` count above the recorded cap.
