# 0012. Blast-radius check on every pull request

Status: accepted

## Context

A change made for the server role often changed the desktop too, and the owner found out only after updating a machine. Layering (ADR 0011) makes cross-role changes visible in the code, but nothing reported which roles a pull request actually changed.

## Decision

CI computes each role's system derivation (`config.system.build.toplevel.drvPath`) on the base branch and on the pull request, and lists the roles whose derivation changed.

A pull request that touches only one profile and changes another role's derivation fails.

Some inputs are shared, and a change to them may legitimately rebuild every role:

- `core/`, `lib/`, and the packages in `pkgs/` that `core/` uses
- `flake.nix` and `flake.lock`
- what the installed CLI is built from, since every role has it: `vexctl/package.nix`, `vexctl/Cargo.toml`, `vexctl/Cargo.lock`, `vexctl/src/` and the embedded `schema/vexos.schema.json`

Test data (profiles, fixtures, the wrapper flake, `vexctl/tests/`) is never an input of the installed CLI; the `vexctl` tests and lints are what read it for the CLI. Those run as their own flake checks, so building the CLI does not run them. A pull request that changes `core/` lists every affected role, and its description must say so. A `flake.lock` update changes every role and is labelled as such.

## Consequences

- "This also touched the desktop" is seen before merging, not after updating.
- The check evaluates every role twice per pull request, which adds CI time.
- Derivation hashes change for harmless reasons too (a package rebuilt for an unrelated input). Those still show up and need a reviewer's eye.

## Enforced by

CI's blast-radius job (`scripts/ci/blast-radius.sh`) on every pull request: it writes the changed fixtures to the job summary, and fails when every changed file is in one profile but a fixture of another role changed. The description rule for `core/` changes is checked in review.
