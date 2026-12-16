# Decision records

One file per decision: `NNNN-short-title.md`, numbered in order, never renumbered. A changed decision gets a new record that supersedes the old one; the old one stays, with its status updated.

## Index

- [0001. Podman is the only container runtime](0001-podman-only-container-runtime.md) (proposed)

## Template

```markdown
# NNNN. Title

Status: proposed | accepted | superseded by NNNN

## Context

The problem and the forces behind it.

## Decision

What we do, stated in the present tense.

## Consequences

What gets easier, what gets harder, what we give up.

## Enforced by

The CI check, lint or test that fails when this decision is broken, or "not yet enforced" plus the issue that tracks adding one.
```
