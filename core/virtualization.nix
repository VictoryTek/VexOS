# The virtualization feature (docs/adr/0035-virtualization.md): a libvirt host
# with QEMU/KVM. The QEMU guest side is core/platform/qemu.nix.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  config = lib.mkIf config.vexos.virtualization.enable {
    virtualisation.libvirtd = {
      enable = true;
      qemu = {
        # Guests of the host's own architecture only.
        package = pkgs.qemu_kvm;
        # Guests of the system daemon run as qemu-libvirtd.
        runAsRoot = false;
        # The TPM 2.0 that Windows 11 asks for.
        swtpm.enable = true;
      };
    };

    # A user's own session daemon, which GNOME Boxes uses, finds swtpm on the
    # PATH; the module puts it only on the system daemon's.
    environment.systemPackages = [ config.virtualisation.libvirtd.qemu.swtpm.package ];

    # The libvirtd module puts Cloud Hypervisor on the PATH of its daemon,
    # which nothing here starts. Masked, it is not part of the system.
    systemd.services.virtchd.enable = false;

    users.users.${config.vexos.user.name}.extraGroups = [ "libvirtd" ];
  };
}
