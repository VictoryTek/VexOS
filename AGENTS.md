# AGENTS.md
**VexOS** — hardware-agnostic NixOS distribution (Nix flake), rebuilt from scratch as the successor to [vexos-nix](https://github.com/VictoryTek/vexos-nix). Languages: Nix, Bash, Rust (`vexctl`). Frameworks: NixOS 26.11 (nixpkgs `nixos-26.11`). Status: skeleton (desktop, htpc and server roles).

## Commands

- Evaluate: only the systems the change touches, one at a time (CI runs `scripts/ci/eval-systems.sh` over every fixture and check): `nix eval .#nixosConfigurations.<fixture>.config.system.build.toplevel.drvPath`
- Build: `nix build .#nixosConfigurations.<fixture>.config.system.build.toplevel`
- Test: CI is the gate. Run a VM test or fixture build locally only to debug it, one at a time (after changing only `docs/recovery.md`, also run `vm-recovery`: CI skips it). All of them: `timeout 120m nix build --max-jobs 1 .#checks.x86_64-linux.vm-desktop .#checks.x86_64-linux.vm-htpc .#checks.x86_64-linux.vm-gaming .#checks.x86_64-linux.vm-development .#checks.x86_64-linux.vm-virtualization .#checks.x86_64-linux.vm-vpn .#checks.x86_64-linux.vm-server .#checks.x86_64-linux.vm-services .#checks.x86_64-linux.vm-recovery .#checks.x86_64-linux.vm-zfs .#checks.x86_64-linux.vm-mergerfs .#checks.x86_64-linux.vm-nas-sync .#checks.x86_64-linux.vm-secrets .#checks.x86_64-linux.vm-installer .#checks.x86_64-linux.vm-upgrade` (VM tests; KVM needs in `docs/ci.md`)
- Schema and option docs: after changing `core/options.nix`, run `scripts/ci/check-schema.sh --write` and `scripts/ci/check-option-docs.sh --write`, and commit `schema/vexos.schema.json` and `docs/options.md`
- Accepted locales: after a nixpkgs update, run `scripts/ci/check-locales.sh --write`, then the schema command, and commit `core/locales.json`
- Reserved login names: after a nixpkgs update or a change that adds a system user, run `scripts/ci/check-reserved-users.sh --write`, then the schema command, and commit `core/reserved-users.json`
- vexctl: `timeout 30m nix build .#checks.x86_64-linux.vexctl .#checks.x86_64-linux.vexctl-lint` (tests, rustfmt, clippy); `nix develop` for cargo; every schema version needs a migration step and `vexctl/tests/migrations/v<N>/{in,out}.json`, enforced by the vexctl tests
- Format: `nix fmt`
- Preflight (final gate, the checks light enough for a local machine; `docs/ci.md` lists the CI-only ones): `bash scripts/preflight.sh`
- Fast verify (also run by the Stop hook): `nix flake show`. Pure evaluation: never add `--impure`.
- Evaluation reads the git tree, so untracked and gitignored files stay out of the world-readable Nix store. Stage a new file (`git add -N <file>`) before evaluating it.

## Repository

- `lib/` — `mkVexosSystem` (the only build path) and the schema generator. `core/` — every role: `options.nix` declares every `vexos.*` option. `profiles/<role>/` — one directory per role. `template/flake.nix` — the installed wrapper.
- `vexctl/` — the Rust CLI that owns the state file; `output.schema.json` is the shape of every `--json` output.
- `schema/` — generated JSON Schema for `vexos.json`. `tests/` — fixtures, VM tests, and broken trees the lints must reject. `scripts/ci/` — the CI checks.
- `docs/adr/` — decision records. The design lives here: read the records touching your area before editing it.
- `docs/agents/` — issue tracker, triage labels, domain-doc conventions.
- vexos-nix is the predecessor and a reference only. Port by rewriting to fit the decision records, one module at a time.

## Constraints

- Hardware-agnostic: machine-specific files (`hardware-configuration.nix`, host settings, keys, password hashes) stay on the machine and out of git.
- Each rule here names its enforcing check once one exists; a rule with none is a candidate for one.
- A profile imports only `core/` and its own files, and uses `mkForce` only on `vexos.<role>.*`; `mkForce` stays under the cap in `scripts/ci/mkforce-cap`; activation scripts and one-shot services need an entry in `scripts/ci/allowlist.txt`. Enforced by `scripts/ci/lint.sh`.
- `template/flake.nix` holds no logic and builds the same system as the fixtures. Enforced by `scripts/ci/check-template.sh`.
- `template/flake.nix` pins `vexos` to the tag `v<version>` of `vexctl/Cargo.toml` (also `vexctl/package.nix`). Enforced by `scripts/ci/check-release.sh`. To cut a release run `scripts/release.sh <version>`, merge, then tag the merge commit.
- `core/locales.json` is generated from the pinned nixpkgs, never hand-edited. Enforced by `scripts/ci/check-locales.sh`.
- `core/reserved-users.json` is generated from the built systems, never hand-edited. Enforced by `scripts/ci/check-reserved-users.sh`.
- Recipes are one command each, run as `vex <recipe>`. Recipe and parameter names of `core/vex/justfile` in the last release stay. Enforced by `scripts/ci/check-recipes.sh` (core recipes only).
- `schema/vexos.schema.json` and `docs/options.md` are generated, never hand-edited. Enforced by `scripts/ci/check-schema.sh` and `scripts/ci/check-option-docs.sh`.
- A new role, desktop environment, flake input or service category needs a decision record first. Enforced for roles and flake inputs by `scripts/ci/lint.sh`: the record names them as `profiles/<name>/` and `inputs.<name>`.
- Comments describe the code as it is now; history belongs in commit messages and decision records. Enforced by `scripts/ci/lint.sh` (history phrases).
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

Merge policy: ask before merging, then merge when the `land` skill's merge rules hold. To make a human click merge instead, change this line to "Merge policy: stop at an open pull request."

## Agent skills

### Issue tracker

Issues are tracked in this repo's GitHub Issues, through the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
