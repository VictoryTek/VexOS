# 0006. One choice per category by default

Status: proposed

## Context

vexos-nix grew five reverse proxies, two DNS ad blockers, four container UIs, five monitoring tools, three desktops and four kernel tracks. Each choice multiplied the outputs and the bug surface, and some were never used. Disabled code was kept "for revert" (DankMaterialShell) although git already provides one.

## Decision

Each category of feature has one choice: one desktop (GNOME), one reverse proxy (Nginx Proxy Manager), one container runtime (Podman, ADR 0001), one container UI (Dockhand), one binary-cache server module (Harmonia).

Adding a second choice to a category, a new category of service, a new role, a new desktop or a new flake input needs a decision record first. The current exceptions, settled in `docs/parity.md`: AdGuard Home and Pi-hole both stay, and GRUB stays beside Limine as a BIOS fallback.

No disabled-but-kept code. Removing a feature deletes it; git is the undo.

## Consequences

- Fewer combinations to test and maintain.
- Trying a new tool costs a decision record, which is a small speed bump on purpose.
- Some convenience is given up when a preferred tool is not the chosen one.

## Enforced by

Partly enforced. `scripts/ci/lint.sh` (CI static job) fails when a flake input or a directory in `profiles/` is named by no decision record that is not superseded. A record names an input as `inputs.<name>` and a role as `profiles/<name>/`, in backticks. `scripts/ci/test-lints.sh` proves the check rejects an unrecorded input, an unrecorded role, and a role named only by a superseded record. Not enforced by a check: a second choice in a category, a new desktop and a new service category, which need review.
