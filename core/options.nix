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
      type = types.enum [
        "none"
        "amd"
        "nvidia"
        "intel"
      ];
      default = "none";
      description = "Graphics driver family.";
    };

    nvidia.branch = mkOption {
      type = types.enum [
        "latest"
        "legacy_580"
      ];
      default = "latest";
      description = "NVIDIA driver branch when gpu is nvidia. latest is nixpkgs' stable driver branch and uses the open kernel modules, which need a Turing (RTX 20xx, GTX 16xx) or newer GPU. legacy_580 uses the closed modules and is required for Maxwell, Pascal and Volta GPUs.";
    };

    display = mkOption {
      type = types.bool;
      default = true;
      description = "Whether the machine runs a desktop session. Desktop, htpc and ephemeral roles always do; a server can turn it off, and the GPU drivers then skip what only a display needs.";
    };

    platform = mkOption {
      type = types.enum [
        "metal"
        "qemu"
      ];
      default = "metal";
      description = "What the system runs on: real hardware or a QEMU/KVM guest.";
    };

    hardware = {
      asus = {
        enable = mkOption {
          type = types.bool;
          default = false;
          description = "ASUS ROG/TUF laptop support: asusd, supergfxd, asusctl, keyboard lighting. Needs ASUS WMI/ACPI interfaces; leave off on ASUS desktop boards and in VMs.";
        };

        batteryChargeLimit = mkOption {
          type = types.ints.between 20 100;
          default = 100;
          description = "Highest battery charge in percent when hardware.asus.enable is set, applied at every boot. 100 means no limit; 80 suits a daily driver.";
        };
      };

      razer.enable = mkOption {
        type = types.bool;
        default = false;
        description = "Razer peripheral support: the OpenRazer driver and daemon for the primary user, and the Polychromatic GUI.";
      };
    };

    locale = mkOption {
      type = types.strMatching "[A-Za-z_]+(\\.[A-Za-z0-9-]+)?(@[A-Za-z0-9]+)?";
      default = "en_US.UTF-8";
      description = "System locale, for example en_US.UTF-8. Set at install.";
    };

    timeZone = mkOption {
      type = types.nullOr types.nonEmptyStr;
      default = null;
      description = "IANA time zone, for example Europe/Berlin. Null leaves it to be set on the running system with timedatectl. Set at install.";
    };

    ssh.passwordLogin = mkOption {
      type = types.bool;
      default = false;
      description = "Allow password login over SSH for the primary user. Off by default; root can never log in over SSH.";
    };

    swap.enable = mkOption {
      type = types.bool;
      default = true;
      description = "An 8 GiB swap file at /var/lib/swapfile on top of the compressed RAM swap. Ignored in a QEMU guest, which never gets one.";
    };

    audit.enable = mkOption {
      type = types.bool;
      default = false;
      description = "Run the audit daemon (auditd), which records security events to /var/log/audit.";
    };

    notify = {
      ntfyUrl = mkOption {
        type = types.nullOr types.nonEmptyStr;
        default = null;
        description = "ntfy topic URL that system events (a failed nix-gc run, and any unit with an OnFailure=notify-failure@%n.service line) are posted to, for example https://ntfy.sh/<random-topic>. Null turns notifications off.";
      };

      tokenFile = mkOption {
        type = types.nullOr (types.strMatching "/.+");
        default = null;
        description = "Absolute path of a file on the machine holding an ntfy access token, sent as a bearer token. The token never goes in vexos.json.";
      };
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
