# 0035. Virtualization as one setting

Status: accepted

## Context

vexos-nix had a virtualization feature toggle: libvirt with QEMU/KVM and the user in the `libvirtd` group, with VirtualBox already switched off (`docs/parity.md` §7). It is separate from running as a QEMU guest, which `platform` sets ([ADR 0004](0004-composable-settings.md)). This adds no role, flake input or service category.

## Decision

- `vexos.virtualization.enable`, off by default, on any role, with or without a display. `vex virtualization-enable` and `vex virtualization-disable` set it.
- libvirt with `qemu_kvm`, so guests of the host's own architecture, and swtpm for an emulated TPM. Guests of the system daemon run as `qemu-libvirtd`, not root.
- The primary user joins `libvirtd` and manages `qemu:///system` with no password.
- QEMU/KVM is the only hypervisor turned on: no VirtualBox or Xen, and the `virtchd` unit is masked, which also keeps Cloud Hypervisor out of the system.
- No graphical manager is added: GNOME Boxes is on every machine with a display already ([ADR 0026](0026-desktop-packages-and-browsers.md)), and a machine without one is managed with `virsh` or from another computer.
- `virtualisation.spiceUSBRedirection`, which lets any user hand a USB device to a guest, stays off.
- libvirt and QEMU are the nixpkgs builds, from the binary cache.
- libvirt's `default` NAT network is not started. `virsh -c qemu:///system net-start default` starts it, and `net-autostart default` keeps it.
- Not carried over: the `PartOf=` workaround on `libvirtd.service`, which a switch off and on does not need here.

## Consequences

- Membership of `libvirtd` amounts to root: a machine definition can give a guest any disk or file of the host.
- The nixpkgs libvirt also has its LXC driver, so a member of `libvirtd` can run `lxc:///system` containers, and QEMU can redirect a USB device the SPICE client already has access to. Removing either means building them here.
- Turning the setting off keeps `/var/lib/libvirt`. The switch stops the daemons in no set order, so a guest still running may be suspended or left running: shut guests down first.

## Enforced by

The `virtualization-*` checks evaluate it on a desktop and a headless server, and check that a desktop and a QEMU guest without it run no libvirt. `vm-virtualization` starts a UEFI guest with a TPM as the primary user, on the system and the session daemon, and switches the setting off and on. The `desktop-virtualization` fixture is a desktop with it. No test runs a guest operating system or uses KVM acceleration: the guests are emulated.
