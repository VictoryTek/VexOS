# 0010. Decision records are the history; docs describe the present

Status: proposed

## Context

About 30% of the Nix in vexos-nix was comments, much of it history ("previously…", "drift fix…"). The README listed five roles where there were six. `AGENTS.md` pointed to a glossary and decision records that did not exist.

## Decision

Decisions with real trade-offs are recorded in `docs/adr/`. Comments describe the code as it is now; history belongs in commit messages and decision records.

Every rule in `AGENTS.md` names the check that enforces it once one exists; a rule without a check is a candidate for one. Option documentation and the README's tables of roles and settings are generated from the option descriptions.

## Consequences

- Comments stay short and accurate.
- Finding why something is the way it is means reading the decision records and git history, not the code.
- Generated docs need a generator and a CI step.

## Enforced by

Partly enforced. `scripts/ci/check-doc-refs.sh` (CI static job) fails when a relative Markdown link in `AGENTS.md`, `README.md`, `GLOSSARY.md` or `docs/` points at a missing file. The comment and check-naming rules are in `AGENTS.md`. `scripts/ci/check-option-docs.sh` (CI static job) fails when `docs/options.md` differs from the docs generated from `core/options.nix`. `scripts/ci/lint.sh` fails on history phrases ("previously", "used to", "no longer", "was removed" and similar) in `#` and `//` comments of `.nix`, `.sh` and `.rs` files. Not yet enforced: README tables of roles and settings generated from the option descriptions.
