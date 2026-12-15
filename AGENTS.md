# AGENTS.md
**VexOS** — hardware-agnostic NixOS distribution (Nix flake), rebuilt from scratch as the successor to [vexos-nix](https://github.com/VictoryTek/vexos-nix). Languages: Nix, Bash. Status: scaffold, no `flake.nix` yet.

## Commands

- Fast verify (also run by the Stop hook): `nix flake show`. Pure evaluation: never add `--impure`. Skipped until `flake.nix` exists.
- Evaluation reads the git tree, so untracked and gitignored files stay out of the world-readable Nix store. Stage a new file (`git add -N <file>`) before evaluating it.
- Build, test and preflight commands land with the skeleton; add each here when it exists.

## Repository

- `docs/adr/` — decision records. The design lives here: read the records touching your area before editing it.
- `docs/agents/` — issue tracker, triage labels, domain-doc conventions.
- vexos-nix is the predecessor and a reference only. Port by rewriting to fit the decision records, one module at a time.

## Constraints

- Hardware-agnostic: machine-specific files (`hardware-configuration.nix`, host settings, keys, password hashes) stay on the machine and out of git.
- Each rule here names its enforcing check once one exists; a rule with none is a candidate for one.
- A new role, desktop environment, flake input or service category needs a decision record first.
- Comments describe the code as it is now; history belongs in commit messages and decision records.
- `system.stateVersion` stays at the value first set for a role.

## Forbidden commands

Never run these. Settings block them where possible.

- `nix flake check` (any form) — reason: evaluates and builds every output at once and can exhaust RAM. Use instead: per-target `nix eval ".#nixosConfigurations.<name>.config.system.build.toplevel.drvPath"`
- `nixos-rebuild switch` and `nixos-rebuild boot` (with or without `sudo`) — reason: they change the live machine; user-initiated only. Use instead: `nixos-rebuild dry-build`

## How to work

State the task's tier in one line before starting. If it fits two, use the larger.

- **Tier 1 — ask or explore** (questions, reading code, anything that changes no files): just answer.
- **Tier 2 — standard change** (bug fix, small feature, config or docs change, tests; a few files, no new dependency, no change to a public interface, schema, or build/CI config).
- **Tier 3 — major change** (new dependency; many files or modules; public interface, schema, or migration; security-sensitive code; build, CI, or deploy config; hard to reverse): plan mode, and **wait for approval** before editing.

For Tier 2 and 3, and whenever a workflow skill runs, load the `land` skill before the first edit: it holds the steps, the git and GitHub rules, review, merging, and commit text. If it is not installed, say so and stop at an open pull request. The user can ask for more or less process ("just do it", "full process"); forbidden commands, verification, review, and the merge rules still apply.

The git guard hook is for accidents: add no rules or parsing to it for contrived bypasses.

Merge policy: ask before merging, then merge when the `land` skill's merge rules hold. Until `.github/workflows/` exists, stop at an open pull request: the user merges. To make a human click merge instead, change this line to "Merge policy: stop at an open pull request."

## Agent skills

### Issue tracker

Issues are tracked in this repo's GitHub Issues, through the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
