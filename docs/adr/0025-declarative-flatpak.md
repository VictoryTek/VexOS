# 0025. Declarative Flatpak through nix-flatpak

Status: accepted

## Context

vexos-nix installed Flatpak apps with hand-rolled one-shot services, stamp files and a banned-apps list ([ADR 0005](0005-declarative-over-imperative.md)). The Craft apps (Wordcraft, GridCraft, PdfCraft, PhotoCraft, craft-anything, SolidCraft) ship only as `.flatpak` bundles on GitHub releases, with no remote, so `flatpak update` cannot move them (`docs/parity.md` §6).

## Decision

This adds a service category: desktop apps, and one flake input, `inputs.nix-flatpak`.

- `vexos.flatpak.enable` is a bool in `core/options.nix`, on by default. It acts only on a machine with `display` on.
- `mkVexosSystem` imports the input's NixOS module, so `template/flake.nix` stays free of inputs ([ADR 0002](0002-one-build-path.md)). `core/flatpak.nix` sets `services.flatpak`: the Flathub remote, the default apps and the Craft bundles.
- The Craft bundles are pinned in `pkgs/craft-apps/pins.json` (version and hash) and fetched at build time. A scheduled workflow opens a pull request that bumps the pins, and `.github/workflows/merge-bumps.yml` merges it once CI passes; a bump reaches a machine on its next rebuild.
- `uninstallUnmanaged` stays off: an app the list never named is never removed. nix-flatpak does remove an app that leaves the list, such as when gaming is turned off ([ADR 0033](0033-gaming.md)), also a system-wide copy that was installed by hand before the list named it. With `flatpak.enable` off nothing is removed ([ADR 0020](0020-migration-from-vexos-nix.md)).
- Not carried over: the banned-apps removal, stamp files, the free-space gate and the migration removes. OnlyOffice, DistroShelf and GIMP are not in the default set. craft-anything and SolidCraft are pinned but installed by the features that need them.
- It is a setting, not a catalog service ([ADR 0017](0017-service-catalog.md)).

## Consequences

- The first activation after boot installs apps from the network; a machine offline then retries on the next activation.
- Every build fetches the bundles, as fixed-output derivations.
- A bump merges with no human review: CI is the only gate between a new upstream bundle and `main`. A failing bump stays open.

## Enforced by

Fixtures `desktop-qemu` (default on) and `desktop-no-flatpak` (off) must evaluate, via `scripts/ci/eval-systems.sh`; the `vm-desktop` test checks the Flatpak service and the app-grid folders; the `craft-apps` check builds the bundles and asserts each declares its app ID; `scripts/ci/lint.sh` requires this record to name `inputs.nix-flatpak`; `check-schema.sh` and `check-option-docs.sh` keep the schema and option docs equal to the declaration.
