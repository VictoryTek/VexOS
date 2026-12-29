# 0003. Host state lives in one typed JSON file

Status: proposed

## Context

vexos-nix kept per-machine state in twelve Nix side-files under `/etc/nixos` (`features.nix`, `server-services.nix`, `hostname.nix`, `bootloader.nix` and others). Bash edited them with regular expressions (`nix_set` in `just/lib.sh`, `scripts/configure-network.py`) and nothing checked them until a rebuild. The flake read them with `pathExists`, which made evaluation impure: every command needed `--impure`, and CI needed a stub hardware file.

## Decision

Each machine has one state file, `/etc/nixos/vexos.json`, read with `lib.importJSON`. It carries a `version` field. Its JSON Schema is generated from the Nix option declarations, so the options are the single definition of what the file may hold.

Only `vexctl` (ADR 0008) writes the file. A change to its format ships with a `vexctl` migration from the previous version and a test of that migration.

Evaluation is pure: nothing reads the filesystem outside the flake and its inputs, and no command uses `--impure`. `local.nix` stays as a free-form escape hatch for settings the schema does not cover; the wrapper imports it if present, and the state file never points into it.

## Consequences

- A typo in a setting fails schema validation in `vexctl`, before any rebuild.
- The regex editing, the side-files, and `--impure` all go away.
- Every format change costs a migration and a test. That cost is the point: it makes format changes deliberate.
- Settings that need Nix expressions do not fit in JSON. They go in `local.nix`, or become a typed option.

## Enforced by

Partly enforced. `scripts/ci/check-schema.sh` (CI static job) fails when `schema/vexos.schema.json` differs from the schema generated from `core/options.nix`, when a fixture fails the schema, or when a file in `tests/schema-invalid/` passes it. CI evaluates every system without `--impure` (`scripts/ci/eval-systems.sh`), so an impure read fails the build. `lib/default.nix` rejects a state file whose `version` it does not read. Its `invalidStateChecks` fail when Nix evaluates a file in `tests/schema-invalid/` or `tests/state-invalid/` (rules between list entries, which only `vexctl` and Nix check) without an error; `vexctl`'s tests fail when `vexctl validate` accepts one. `vexctl`'s tests (CI's vexctl job) fail when a schema version has no migration step or no `vexctl/tests/migrations/v<N>/{in,out}.json` case, and when a recorded case does not migrate to its expected output.
