# Decision records

One file per decision: `NNNN-short-title.md`, numbered in order, never renumbered. A changed decision gets a new record that supersedes the old one; the old one stays, with its status updated.

Use the next unused number and add one entry under **Index**. The boot and GPU records share a historical number. Cite them as [ADR 0019-boot-loader](0019-boot-loader.md) and [ADR 0019-gpu-modules](0019-gpu-modules.md). Keep their filenames and headings stable. [The documentation check](../../scripts/ci/check-doc-refs.sh) checks index coverage, IDs and citations.

A proposal can describe code that ships today. See the [parity inventory](../parity.md) for implementation status and open decisions.

## Index

- [0001. Podman is the only container runtime](0001-podman-only-container-runtime.md) (proposed)
- [0002. One build path](0002-one-build-path.md) (accepted)
- [0003. Host state lives in one typed JSON file](0003-host-state-in-one-json-file.md) (proposed)
- [0004. Composable settings instead of an output matrix](0004-composable-settings.md) (proposed)
- [0005. Declarative configuration over imperative fix-ups](0005-declarative-over-imperative.md) (accepted, home-manager clause superseded by 0023 and 0026)
- [0006. One choice per category by default](0006-one-choice-per-category.md) (proposed)
- [0007. No personal data in the distro; secrets through sops-nix](0007-no-personal-data-and-sops-secrets.md) (proposed, Tailscale default superseded by 0022, see 0018 and 0020 for installation)
- [0008. vexctl: one typed CLI in Rust](0008-vexctl-typed-cli.md) (proposed; recipe clause superseded by 0016)
- [0009. CI builds and tests, not only evaluates](0009-ci-builds-and-tests.md) (proposed)
- [0010. Decision records are the history; docs describe the present](0010-decision-records-and-present-tense-docs.md) (proposed)
- [0011. Layers with one-way imports](0011-layers-and-one-way-imports.md) (accepted)
- [0012. Blast-radius check on every pull request](0012-blast-radius-check.md) (accepted)
- [0013. Hosts follow releases; a private fleet repo tests real machines](0013-releases-and-fleet.md) (proposed)
- [0014. garnix is the binary cache](0014-garnix-binary-cache.md) (superseded by 0015)
- [0015. No hosted binary cache until Harmonia](0015-no-hosted-binary-cache.md) (accepted)
- [0016. Recipes: a thin `vex` command over vexctl](0016-vex-recipes.md) (accepted)
- [0017. Service catalog in the state file, read by vexctl](0017-service-catalog.md) (accepted)
- [0018. One installer: `vexctl install`, disko for the disk](0018-installer.md) (proposed)
- [0019-boot-loader. Limine boots every machine, GRUB is the BIOS fallback](0019-boot-loader.md) (proposed)
- [0019-gpu-modules. GPU modules in core, switched by `gpu` and `display`](0019-gpu-modules.md) (accepted)
- [0020. Migration from vexos-nix: a one-time import, in place where the role allows](0020-migration-from-vexos-nix.md) (proposed, import pending #61)
- [0021. Vendor hardware support as opt-in `hardware.*` settings in core](0021-vendor-hardware-opt-ins.md) (accepted)
- [0022. Network settings: static IP, Tailscale and remote storage in the state file](0022-network-settings.md) (accepted)
- [0023. GNOME desktop baseline in core, role settings in profiles](0023-gnome-desktop-baseline.md) (accepted)
- [0024. gliff remote desktop](0024-gliff-remote-desktop.md) (accepted)
- [0025. Declarative Flatpak through nix-flatpak](0025-declarative-flatpak.md) (accepted)
- [0026. Desktop packages, browsers and shell without home-manager](0026-desktop-packages-and-browsers.md) (accepted)
- [0027. HTPC role](0027-htpc-role.md) (accepted)
- [0028. Server role](0028-server-role.md) (accepted)
- [0029. Restic backups of the services' data](0029-restic-backups.md) (accepted)
- [0030. ZFS pools, listed in the state file](0030-zfs-pools.md) (accepted)
- [0031. A mergerfs pool with SnapRAID parity](0031-mergerfs-snapraid.md) (accepted)
- [0032. NAS sync jobs](0032-nas-sync-jobs.md) (accepted)
- [0033. Gaming as one setting](0033-gaming.md) (accepted)
- [0034. Development as one setting](0034-development.md) (accepted)
- [0035. Virtualization as one setting](0035-virtualization.md) (accepted)
- [0036. 3D printing as one setting](0036-print3d.md) (accepted)
- [0037. PIA VPN and kill switch as one setting](0037-vpn.md) (accepted)
- [0038. DNS resolver and ad blocking](0038-dns-and-ad-blocking.md) (accepted)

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
