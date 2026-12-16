# QEMU/KVM guest: guest agent, SPICE clipboard and display resizing, virtio
# drivers in the initrd.
{ config, lib, ... }:
{
  config = lib.mkIf (config.vexos.platform == "qemu") {
    services.qemuGuest.enable = true;
    services.spice-vdagentd.enable = true;
    boot.initrd.availableKernelModules = [
      "virtio_pci"
      "virtio_blk"
      "virtio_scsi"
      "virtio_net"
    ];
  };
}
