# CI and preflight

`bash scripts/preflight.sh` runs on any machine with Nix and flakes. It and `.github/workflows/ci.yml` both call `scripts/ci/checks.sh`. Preflight runs the `static` and `vexctl` groups; `eval` needs too much memory for every change, so CI runs it:

| Group | Checks | CI job |
|---|---|---|
| `static` | Format, shellcheck, lints and their broken trees, CI coverage, documentation links, generated files, fixtures, release pin, installer release choice, recipes | Static checks |
| `eval` | Every fixture and flake check evaluates (`vm-desktop` and `vm-secrets` excepted), including the GPU display checks; app bundle IDs, binary cache settings, installed template | Evaluate systems and template |
| `vexctl` | Build, tests, rustfmt, clippy | vexctl tests and lints |

Run one group with `scripts/ci/checks.sh <group>`. Outside CI a lock lets one run at a time.

## When CI runs what

A pull request, a manual run, a release tag and the nightly run on `main` run every job, except that a documentation-only pull request skips the VM tests and only a pull request has a blast radius. On a pull request, a fixture build or VM test whose derivation is the same as on the base branch stops early: every input is the same, so the result is too (`scripts/ci/unchanged.sh`). A change to the CI workflow runs them all. The installer and updater tests read the whole repository, so they always run. A push to `main` skips the fixture builds and VM tests. A nightly failure means `main` broke: fix it before a release.

## CI only

These are too slow or need more than preflight should ask of a machine. CI is their gate: run one locally only to debug it, one at a time (`docs/recovery.md` below is the exception).

### Fixture builds

CI builds every directory of `tests/fixtures/`, one runner each. Locally, one at a time:

```sh
timeout 60m nix build --no-link .#nixosConfigurations.<fixture>.config.system.build.toplevel
```

### VM tests

One per role, gaming, development, virtualization, VPN, services, recovery, ZFS, secrets, installer and upgrade. CI runs each on its own runner, side by side, and the installer and upgrade tests as one runner per part (`vm-installer.entries.<role>`, `vm-upgrade.entries.<path>`). It skips them when a change touches only `docs/` and `.md` files (`scripts/ci/docs-only.sh`); release tags and manual runs always run them.

```sh
timeout 120m nix build --max-jobs 1 --print-build-logs \
  .#checks.x86_64-linux.vm-desktop \
  .#checks.x86_64-linux.vm-htpc \
  .#checks.x86_64-linux.vm-gaming \
  .#checks.x86_64-linux.vm-development \
  .#checks.x86_64-linux.vm-virtualization \
  .#checks.x86_64-linux.vm-vpn \
  .#checks.x86_64-linux.vm-server \
  .#checks.x86_64-linux.vm-services \
  .#checks.x86_64-linux.vm-recovery \
  .#checks.x86_64-linux.vm-zfs \
  .#checks.x86_64-linux.vm-mergerfs \
  .#checks.x86_64-linux.vm-nas-sync \
  .#checks.x86_64-linux.vm-secrets \
  .#checks.x86_64-linux.vm-installer \
  .#checks.x86_64-linux.vm-upgrade
```

A change to `docs/recovery.md` alone is one CI skips, so run `vm-recovery` by hand: it runs that page's commands.

They need:

- An x86_64 Linux host with KVM: `test -w /dev/kvm`. Inside a virtual machine, nested virtualization must be on.
- The `kvm` and `nixos-test` system features in the Nix daemon (`nix config show system-features`). NixOS sets both when KVM is present. Elsewhere add `system-features = nixos-test benchmark big-parallel kvm` to `/etc/nix/nix.conf`.
- Memory: the installer and upgrade VMs use up to 6 GiB each. `--max-jobs 1` runs one build at a time.

### Blast radius

Pull requests only: fails when a change to one profile alone changes a system of another role ([ADR 0012](adr/0012-blast-radius-check.md)). Locally, with the change committed:

```sh
scripts/ci/blast-radius.sh origin/main
```

### Release tag

On a `v*` tag `.github/workflows/release.yml` checks the tag against the version, then runs the CI workflow with the fixture builds and VM tests:

```sh
scripts/ci/check-release.sh --tag v<version>
```

## Enforced by

`scripts/ci/check-ci-coverage.sh` fails when the workflow misses a group, preflight misses one other than `eval`, the workflow runs a check script of its own, or a `vm-` check of the flake is missing from the workflow, this file or `AGENTS.md`. Not enforced: a check written directly into the workflow as a command rather than a script.
