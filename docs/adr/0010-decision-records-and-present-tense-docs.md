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

Partly enforced: the comment rule and the check-naming rule are in `AGENTS.md`. Not yet enforced by a check. Lands with the skeleton (step 3): CI fails when a file referenced from `AGENTS.md` or the README is missing, and when generated docs differ from the committed ones. Candidate: a lint for history phrases ("previously", "used to") in comments.
