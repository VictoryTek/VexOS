# VexOS

A personal NixOS distribution: one flake that builds every machine from a **Role** plus a few settings, with no machine-specific files in git.

## Language

**Role**:
The purpose a machine is installed for (desktop, server, htpc, **Ephemeral**). A machine has exactly one; changing it means a reinstall.
_Avoid_: Profile, variant, flavour

**Recipe**:
One command a machine's owner runs as `vex <recipe>`, such as `rebuild` or `rollback`. Each is a single call into `vexctl`; logic belongs in `vexctl`, not in the recipe.
_Avoid_: Script, task, alias

**Fragment**:
The recipes of one module, in a justfile beside it. A machine's `vex` lists the core recipes plus the fragments of the modules it has.
_Avoid_: Plugin, extension

**Ephemeral**:
The **Role** whose root filesystem is wiped on every boot, keeping only an explicit persist list. It makes no security promise beyond that.
_Avoid_: Stateless, secure, privacy role
