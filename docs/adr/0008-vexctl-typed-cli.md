# 0008. vexctl: one typed CLI in Rust

Status: proposed; recipe clause superseded by [0016](0016-vex-recipes.md)

## Context

vexos-nix had about 13.7k lines of bash and just: install scripts, the `vexos-update` and `vexos-deploy` tools, and the just recipes. VexPortal and Up read their text output, including a `VEXOS_CACHE_BLOCK:` prefix protocol. The bash edited Nix files with regular expressions.

## Decision

`vexctl` is the single tool that installs, configures, updates and deploys VexOS. It is written in Rust. It owns the state file (ADR 0003): it validates every write against the schema and runs format migrations.

Every command can output JSON, and VexPortal and Up use that instead of parsing text. Rebuilds use `nh` and diffs use `nvd` where they fit.

The `just` recipe names and parameter order stay as they are (a contract with VexPortal and with muscle memory); each recipe becomes a thin call into `vexctl`.

## Consequences

- Types catch state-file errors that bash could not.
- The schema types can be generated from the same JSON Schema that the Nix options produce.
- Rust is slower to write than bash for small fixes, and `vexctl` needs its own build, tests and release in CI.
- New versions of VexPortal and Up are needed to read the JSON output; old versions stay on old hosts until cutover.

## Enforced by

Partly enforced. `vexctl`'s CLI tests check every `--json` output against `vexctl/output.schema.json`, and its lint check runs rustfmt and clippy with warnings denied (CI's vexctl job). Not yet enforced: that every `just` recipe name and parameter order in the previous release still exists, which lands with the recipes.
