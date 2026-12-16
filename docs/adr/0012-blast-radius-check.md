# 0012. Blast-radius check on every pull request

Status: proposed

## Context

A change made for the server role often changed the desktop too, and the owner found out only after updating a machine. Layering (ADR 0011) makes cross-role changes visible in the code, but nothing reported which roles a pull request actually changed.

## Decision

CI computes each role's system derivation (`config.system.build.toplevel.drvPath`) on the base branch and on the pull request, and lists the roles whose derivation changed.

A pull request that touches only one profile and changes another role's derivation fails. A pull request that changes `core/` lists every affected role, and its description must say so. A `flake.lock` update changes every role and is labelled as such.

## Consequences

- "This also touched the desktop" is seen before merging, not after updating.
- The check evaluates every role twice per pull request, which adds CI time.
- Derivation hashes change for harmless reasons too (a package rebuilt for an unrelated input). Those still show up and need a reviewer's eye.

## Enforced by

Not yet enforced. Lands with the skeleton (step 3) as a CI job that posts the changed-roles list on the pull request and fails on a single-profile change that alters another role.
