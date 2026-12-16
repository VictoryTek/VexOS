# VexOS

A personal NixOS distribution: one flake that builds every machine from a **Role** plus a few settings, with no machine-specific files in git.

## Language

**Role**:
The purpose a machine is installed for (desktop, server, htpc, **Ephemeral**). A machine has exactly one; changing it means a reinstall.
_Avoid_: Profile, variant, flavour

**Ephemeral**:
The **Role** whose root filesystem is wiped on every boot, keeping only an explicit persist list. It makes no security promise beyond that.
_Avoid_: Stateless, secure, privacy role
