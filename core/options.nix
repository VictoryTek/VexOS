# Every `vexos.*` option. vexos.json sets them; lib/schema.nix turns these
# declarations into the file's JSON Schema. Declarations only: no config here.
{ lib, ... }:
let
  inherit (lib) mkOption types;

  # A role exists when profiles/<role>/ exists.
  roles = lib.attrNames (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir ../profiles)
  );
in
{
  options.vexos = {
    stateVersion = mkOption {
      type = types.strMatching "[0-9]{2}\\.[0-9]{2}";
      description = "NixOS release this machine was first installed with. Set once by the installer and never changed.";
    };

    hostName = mkOption {
      type = types.strMatching "[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?";
      description = "Network host name.";
    };

    role = mkOption {
      type = types.enum roles;
      description = "What the machine is for. Changing it means a reinstall.";
    };

    gpu = mkOption {
      type = types.enum [ "none" ];
      default = "none";
      description = "Graphics driver family.";
    };

    platform = mkOption {
      type = types.enum [
        "metal"
        "qemu"
      ];
      default = "metal";
      description = "What the system runs on: real hardware or a QEMU/KVM guest.";
    };

    kernel = mkOption {
      type = types.enum [
        "latest"
        "lts"
      ];
      default = "lts";
      description = "Kernel track: newest mainline release, or nixpkgs' default long-term release. Each role sets its own default.";
    };

    boot = {
      loader = mkOption {
        type = types.enum [
          "limine"
          "grub"
        ];
        default = "limine";
        description = "Boot loader. GRUB is a fallback for BIOS machines only.";
      };

      firmware = mkOption {
        type = types.enum [
          "uefi"
          "bios"
        ];
        default = "uefi";
        description = "Firmware the machine boots with.";
      };

      device = mkOption {
        type = types.nullOr types.nonEmptyStr;
        default = null;
        description = "Disk the boot loader is installed to on BIOS machines, for example /dev/disk/by-id/…. Required when firmware is bios.";
      };
    };

    # One `<name>.enable` bool per server service, added by the service's own
    # declaration. The names here are the catalog `vexctl service` reads.
    services = { };

    user = {
      name = mkOption {
        type = types.strMatching "[a-z_][a-z0-9_-]{0,31}";
        description = "Login name of the machine's primary user. Its password is set at install, not here.";
      };

      sshKeys = mkOption {
        type = types.listOf types.nonEmptyStr;
        default = [ ];
        description = "SSH public keys allowed to log in as the primary user.";
      };
    };
  };
}
