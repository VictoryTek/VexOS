# Every `vexos.*` option. vexos.json sets them; lib/schema.nix turns these
# declarations into the file's JSON Schema. Declarations only: no config here.
{ lib, ... }:
let
  inherit (lib) mkOption types;

  octet = "(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])";
  ipv4 = "(${octet}\\.){3}${octet}";

  # The path of a secret file on the machine. A flake directory that is not a
  # git tree is copied into the world-readable Nix store, so nothing under it or
  # the store is accepted, nor a spelling (//, . or ..) that could hide either.
  # lib/schema.nix puts `forbidden` into the file's schema.
  secretFile =
    pattern:
    let
      forbidden = "/(etc/nixos|nix/store)(/.*)?|.*//.*|.*/[.][.]?(/.*)?|.*/";
    in
    types.addCheck (types.strMatching pattern) (p: builtins.match forbidden p == null)
    // {
      name = "secretFile";
      description = "absolute path of a file outside /etc/nixos and /nix/store";
      inherit forbidden;
    };

  # A directory on the machine, without a spelling (//, . or ..) that would
  # hide that one path holds another.
  localPath =
    let
      forbidden = ".*//.*|.*/[.][.]?(/.*)?";
    in
    types.addCheck (types.strMatching "/.+") (p: builtins.match forbidden p == null)
    // {
      name = "localPath";
      description = "absolute path without //, . or .. parts";
      inherit forbidden;
    };

  # The locales glibc builds as `<name>/UTF-8`, which is what NixOS asks for.
  # scripts/ci/check-locales.sh generates the list from the pinned nixpkgs.
  locales = lib.importJSON ./locales.json;
  locale = types.addCheck types.str (l: lib.elem l locales) // {
    name = "locale";
    description = "locale glibc supports in UTF-8";
    values = locales;
  };

  # A login name no VexOS account has. scripts/ci/check-reserved-users.sh
  # generates the list from the systems of every role.
  reservedUsers = lib.importJSON ./reserved-users.json;
  userName =
    let
      pattern = "[a-z_][a-z0-9_-]{0,30}";
    in
    types.addCheck (types.strMatching pattern) (n: !(lib.elem n reservedUsers))
    // {
      name = "userName";
      description = "login name matching the pattern ${pattern} that no system account has";
      reserved = reservedUsers;
    };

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
      type = locale;
      default = "en_US.UTF-8";
      description = "System locale, for example en_US.UTF-8. Set at install.";
    };

    timeZone = mkOption {
      type = types.nullOr (types.strMatching "[^ ]+");
      default = null;
      description = "IANA time zone, for example Europe/Berlin. Null leaves it to be set on the running system with timedatectl. Set at install.";
    };

    ssh.passwordLogin = mkOption {
      type = types.bool;
      default = false;
      description = "Allow password login over SSH for the primary user. Off by default; root can never log in over SSH. While on, gliff leaves a locked screen locked.";
    };

    network.staticWired = mkOption {
      type = types.nullOr (
        types.submodule {
          options = {
            address = mkOption {
              type = types.strMatching "${ipv4}/(3[0-2]|[12]?[0-9])";
              example = "192.168.1.10/24";
              description = "IPv4 address with prefix length.";
            };
            gateway = mkOption {
              type = types.strMatching ipv4;
              example = "192.168.1.1";
              description = "Default IPv4 gateway.";
            };
            dns = mkOption {
              type = types.listOf (types.strMatching ipv4);
              default = [
                "1.1.1.1"
                "9.9.9.9"
              ];
              description = "IPv4 DNS servers.";
            };
          };
        }
      );
      default = null;
      description = "A static IPv4 address for the wired network. Null uses DHCP. The profile has no interface name, so it applies to any wired interface and survives a kernel renaming it.";
    };

    tailscale.enable = mkOption {
      type = types.bool;
      default = true;
      description = "Run the Tailscale daemon. Joining a tailnet is a one-time login with `vex setup-tailscale`. Routes other nodes advertise are never accepted.";
    };

    gaming.enable = mkOption {
      type = types.bool;
      default = false;
      description = "Gaming: Steam with Proton-GE, GameMode, gamescope, MangoHud, Wine, RetroArch, Ryubing, CurseForge, WowUp, and from Flathub Lutris, ProtonPlus, PrismLauncher, Vesktop and Discord (none of the Flathub apps while `flatpak.enable` is off), with kernel tuning and the SCX LAVD scheduler. Needs a display. Opens the Steam Remote Play ports to the network. Turning it off, with `flatpak.enable` still on, uninstalls those Flathub apps, also a system-wide copy you installed yourself before. Most of it is unfree or downloads unfree games.";
    };

    development.enable = mkOption {
      type = types.bool;
      default = false;
      description = "Development tools: Python with uv and ruff, Node, Bun, pnpm, TypeScript, Go, Rust through rustup, gcc, make, gh, nil, Docker Compose on Podman, and the Claude Code, Codex, opencode, PhotoCraft and SolidCraft command-line tools. A machine with a display also gets VSCodium, T3 Code, ChatGPT and opencode desktop, and from Flatpak GitHub Desktop Plus and Craft Anything (neither while `flatpak.enable` is off). Claude Code and ChatGPT are unfree. Turning it off, with `flatpak.enable` still on, uninstalls those two Flatpak apps.";
    };

    virtualization.enable = mkOption {
      type = types.bool;
      default = false;
      description = "Run virtual machines on this one: libvirt with QEMU/KVM and an emulated TPM, on any role. The primary user joins the `libvirtd` group and manages the system's machines with no password, which amounts to root: a machine definition can hand a guest any disk or file of the host. Shut your guests down before turning it off; /var/lib/libvirt is kept.";
    };

    print3d.enable = mkOption {
      type = types.bool;
      default = false;
      description = "3D printing: Blender and OrcaSlicer from Flathub, and SolidCraft parametric CAD. All are Flatpaks, so it needs `display` and `flatpak.enable` on. Turning it off uninstalls them while `flatpak.enable` stays on, also a system-wide copy you installed yourself before.";
    };

    vpn = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = "Private Internet Access VPN (WireGuard, with OpenVPN as backup) with an nftables kill switch and, with `display` on, the vex-vpn app and tray icon. The primary user connects and changes region without a password. PIA tunnels only IPv4, so while it is connected or the kill switch is on, no IPv6 leaves the machine except inside Tailscale. Needs a PIA account: `vex vpn-login` stores it.";
      };

      protocol = mkOption {
        type = types.enum [
          "wireguard"
          "openvpn"
        ];
        default = "wireguard";
        description = "Tunnel protocol until `vex vpn-protocol` or the app chooses another.";
      };

      region = mkOption {
        type = types.strMatching "[a-z0-9_-]+";
        default = "auto";
        description = "PIA region id until `vex vpn-region` or the app chooses another; `auto` takes the fastest.";
      };

      autoConnect = mkOption {
        type = types.bool;
        default = false;
        description = "Connect the VPN at boot.";
      };

      credentialsFile = mkOption {
        type = secretFile "/.+";
        default = "/var/lib/vexos-vpn/credentials";
        description = "Path of a file holding the PIA username on line 1 and the password on line 2. `vex vpn-login` writes the default one. Another path, such as a sops secret under /run/secrets, is yours to manage, and signing in from the app is then off.";
      };

      killSwitch = {
        mode = mkOption {
          type = types.enum [
            "off"
            "manual"
            "always"
          ];
          default = "manual";
          description = "Kill switch, which blocks internet traffic outside the tunnel. `manual` starts off at boot and the primary user turns it on and off. `always` is on before the network comes up, and turning it off asks for a password and lasts until the next boot, rebuild or NetworkManager restart. `off` installs none. A rebuild that must download something fails while it blocks and the VPN is down.";
        };

        allowLan = mkOption {
          type = types.bool;
          default = true;
          description = "With the kill switch on, still reach the local network (private, link-local and multicast addresses), except its DNS.";
        };
      };
    };

    gliff.enable = mkOption {
      type = types.bool;
      default = true;
      description = "Install gliff, a remote desktop that connects over SSH. Only a machine with `display` on installs it. It unlocks a locked screen for the SSH user who connects, unless `ssh.passwordLogin` is on.";
    };

    htpc = {
      cec.enable = mkOption {
        type = types.bool;
        default = false;
        description = "HTPC TV remote input over HDMI-CEC: the TV remote's arrows, Select, Back and Home control the launcher. Needs a CEC adapter such as a Pulse-Eight USB-CEC. Only the htpc role acts on it.";
      };

      gamepadHomeButton = mkOption {
        type = types.bool;
        default = false;
        description = "Map the gamepad Guide button to the launcher's home key. Only the htpc role acts on it.";
      };
    };

    flatpak.enable = mkOption {
      type = types.bool;
      default = true;
      description = "Manage Flatpak declaratively: Flathub, the default apps and the Craft app bundles. Only a machine with `display` on installs them.";
    };

    backup = {
      repository = mkOption {
        # A local path or a server; restic's cloud backends need credentials
        # there is no setting for.
        type = types.nullOr (types.strMatching "/.+|(sftp|rest):.+");
        default = null;
        example = "/mnt/backup/restic";
        description = "Where restic keeps the backups of the services' data: a directory on a backup disk or mounted share, or an sftp: or rest: server. One repository for each machine. Null turns backups off. `vex backup-init` creates it; a password in a rest: URL would be readable by every user.";
      };

      passwordFile = mkOption {
        type = types.nullOr (secretFile "/.+");
        default = null;
        description = "Absolute path of a file on the machine holding the repository password, for example /run/secrets/backup-password from sops (docs/adr/0007-no-personal-data-and-sops-secrets.md). Required with repository. Keep a copy elsewhere: without it the backups cannot be read.";
      };

      schedule = mkOption {
        type = types.nullOr types.nonEmptyStr;
        default = "daily";
        description = "When to back up, as a systemd calendar event such as daily or 03:00, in local time or ending in UTC; a named time zone is refused. Null leaves only `vex backup-now`. Services are stopped while their data is read.";
      };
    };

    storage.nasSync = mkOption {
      type = types.listOf (
        types.submodule {
          options = {
            name = mkOption {
              type = types.strMatching "[a-z0-9][a-z0-9-]*";
              description = "Name of the job: its units are nas-sync-<name>.";
            };

            source = mkOption {
              type = localPath;
              example = "/mnt/nas-media/tv/";
              description = "Directory to copy from, on this machine. With a trailing slash its contents are copied, without one the directory itself. An empty or missing one is refused.";
            };

            destination = mkOption {
              type = localPath;
              example = "/storage/tv/";
              description = "Directory to copy to, on this machine and not on the system disk.";
            };

            delete = mkOption {
              type = types.bool;
              default = true;
              description = "Mirror: delete from the destination what the source does not have, and with it anything else put there. False only adds and overwrites.";
            };

            keepDeletedDays = mkOption {
              type = types.nullOr (types.ints.between 1 36500);
              default = null;
              description = "Keep what a run deletes or overwrites for this many days in keepDeletedDir. Null discards it. Old copies are removed only after a successful run.";
            };

            keepDeletedDir = mkOption {
              type = types.nullOr localPath;
              default = null;
              example = "/storage/.nas-sync-deleted/tv";
              description = "Directory for the copies keepDeletedDays keeps, one dated folder per run that only root can open, outside every job's source and destination.";
            };

            extraOptions = mkOption {
              type = types.listOf (types.strMatching "-.+");
              default = [ ];
              example = [
                "--no-owner"
                "--no-group"
              ];
              description = "More rsync options, such as those for a CIFS destination that cannot take owners. Each starts with a dash. They are passed as written and can undo the other settings.";
            };

            schedule = mkOption {
              type = types.nullOr types.nonEmptyStr;
              default = "monthly";
              description = "When to run, as a systemd calendar event such as daily or Sun 03:00. Null runs it only by `vex nas-sync-now`. A named time zone is refused.";
            };
          };
        }
      );
      default = [ ];
      description = "Jobs that copy one directory to another with rsync, such as between mounted NAS shares or from a share to a local disk.";
    };

    storage.remote = mkOption {
      type = types.listOf (
        types.submodule {
          options = {
            type = mkOption {
              type = types.enum [
                "nfs"
                "cifs"
              ];
              description = "Protocol: nfs, or cifs (SMB).";
            };
            server = mkOption {
              type = types.strMatching "[A-Za-z0-9]([A-Za-z0-9.:-]*[A-Za-z0-9])?";
              example = "192.168.1.20";
              description = "Host name or IP address of the file server.";
            };
            export = mkOption {
              type = types.strMatching "/|/?[A-Za-z0-9][A-Za-z0-9 ._/$-]*";
              example = "/tank/media";
              description = "NFS export path, or CIFS share name.";
            };
            mountPoint = mkOption {
              type = types.strMatching "/[A-Za-z0-9._/-]*[A-Za-z0-9._-]";
              example = "/mnt/nas-media";
              description = "Absolute local directory the share is mounted on.";
            };
            credentialsFile = mkOption {
              type = types.nullOr (secretFile "/[A-Za-z0-9._/-]+");
              default = null;
              description = "CIFS only, required there: absolute path of a file on the machine with username= and password= lines, for example /run/secrets/nas-credentials from sops (docs/adr/0007-no-personal-data-and-sops-secrets.md). The file never enters the state file.";
            };
            uid = mkOption {
              type = types.nullOr types.ints.unsigned;
              default = null;
              description = "CIFS only: local user id the files appear to belong to (default root). The owner can write.";
            };
            gid = mkOption {
              type = types.nullOr types.ints.unsigned;
              default = null;
              description = "Group id that has write access on the server. On CIFS the files belong to the local group with this id: the NixOS group that already owns it, such as users (100), or else a new media group. On NFS the server's export must grant it. Every entry that sets it uses the same value.";
            };
          };
        }
      );
      default = [ ];
      description = "NFS and CIFS shares to mount from another machine, such as a NAS. They mount on first use and never block boot. `vex remote-storage-attach-nfs` and `vex remote-storage-attach-cifs` add one.";
    };

    storage.mergerfs =
      let
        # A disk of the pool or of its parity: its mount is /mnt/<name> and its
        # filesystem is found by UUID.
        disks =
          pattern:
          mkOption {
            type = types.listOf (
              types.submodule {
                options = {
                  name = mkOption {
                    type = types.strMatching pattern;
                    description = "Short name of the disk, mounted at /mnt/<name>.";
                  };
                  uuid = mkOption {
                    type = types.strMatching "[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}";
                    description = "UUID of the filesystem on the disk.";
                  };
                  fsType = mkOption {
                    type = types.enum [
                      "ext4"
                      "xfs"
                    ];
                    default = "ext4";
                    description = "Filesystem on the disk.";
                  };
                };
              }
            );
            default = [ ];
          };
      in
      {
        disks = disks "disk[1-9][0-9]?" // {
          description = "Disks pooled by mergerfs into /storage, each keeping its own files. Empty means no pool. /storage is mounted only while every listed disk is. The pool has no redundancy of its own: see storage.mergerfs.parity. `vex mergerfs-add` formats an empty disk and adds it, `vex mergerfs-adopt` adds one with its files.";
        };

        parity = disks "parity[1-6]" // {
          description = "Disks that hold SnapRAID parity of the pool, named parity1 to parity6 without gaps, each at least as large as the largest pool disk. With one or more, SnapRAID refreshes the parity daily and checks part of the data weekly; files changed since the last refresh are not protected. `vex mergerfs-add-parity` adds one.";
        };

        minFreeSpace = mkOption {
          type = types.strMatching "[1-9][0-9]*[KMG]";
          default = "20G";
          description = "New files go to the pool disk with the most free space; a disk with less than this is left out, and when all have less, nothing new can be written.";
        };
      };

    storage.zfs = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = "Use ZFS pools on this machine: the kernel module and tools, the import of the pools listed in storage.zfs.pools at boot and a monthly scrub of them. Needs storage.zfs.hostId. `vex zfs-enable` sets both; reboot before creating or importing a pool.";
      };

      hostId = mkOption {
        type = types.nullOr (
          types.addCheck (types.strMatching "[0-9a-f]{8}") (id: id != "00000000")
          // {
            description = "8 lowercase hexadecimal digits, not all zero";
          }
        );
        default = null;
        example = "9f3c1a7e";
        description = "This machine's identity to ZFS: 8 hexadecimal digits that no other machine has. A pool remembers the last machine that used it and is not imported by another without force. Keep the value across reinstalls; a machine from vexos-nix keeps the networking.hostId in its host.nix.";
      };

      pools = mkOption {
        type = types.listOf (types.strMatching "[A-Za-z][A-Za-z0-9_.-]*");
        default = [ ];
        example = [ "tank" ];
        description = "ZFS pools to import at boot. A pool that is not listed stays unimported after a reboot. `vex zfs-create` and `vex zfs-import` add to the list.";
      };
    };

    swap.enable = mkOption {
      type = types.bool;
      default = true;
      description = "An 8 GiB swap file at /var/lib/swapfile on top of the compressed RAM swap. Ignored in a QEMU guest, which never gets one.";
    };

    audit.enable = mkOption {
      type = types.bool;
      default = false;
      description = "Run the audit daemon (auditd), which records security events to /var/log/audit. Each role sets its own default: on for server, off for the others. Turning it off on a running machine stops the daemon at the next reboot.";
    };

    notify = {
      ntfyUrl = mkOption {
        type = types.nullOr types.nonEmptyStr;
        default = null;
        description = "ntfy topic URL that system events (a failed nix-gc run, and any unit with an OnFailure=notify-failure@%n.service line) are posted to, for example https://ntfy.sh/<random-topic>. Null turns notifications off.";
      };

      tokenFile = mkOption {
        type = types.nullOr (secretFile "/.+");
        default = null;
        description = "Absolute path of a file on the machine holding an ntfy access token, sent as a bearer token, for example /run/secrets/ntfy-token from sops (docs/adr/0007-no-personal-data-and-sops-secrets.md). The token never goes in vexos.json.";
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
        # nodev is GRUB's word for installing to no disk.
        type = types.nullOr (types.strMatching "/.+|nodev");
        default = null;
        description = "Disk the boot loader is installed to on BIOS machines, for example /dev/disk/by-id/…. Required when firmware is bios.";
      };
    };

    # One `<name>.enable` bool per server service, added by the service's own
    # declaration, next to any settings of its own. The names here are the
    # catalog `vexctl service` reads.
    services = {
      adguard.enable = mkOption {
        type = types.bool;
        default = false;
        description = "Run AdGuard Home, a DNS server that blocks ads and trackers, on port 53, with a web interface on port 3080. The login is admin with a password made at the first start: `sudo cat /var/lib/private/AdGuardHome/initial-password`. It answers this machine and private network addresses. It asks Unbound when that is enabled, and Quad9 otherwise; that choice and the ports are set again at every start. This machine and the others keep their DNS settings until you point them here (docs/dns.md).";
      };

      cockpit.enable = mkOption {
        type = types.bool;
        default = false;
        description = "Run Cockpit, a web interface for administering the machine, on port 9090, with the Navigator, File Sharing and Identities plugins. Anyone on the network who knows the name and password of an account with sudo controls the machine. Also starts Samba (port 445) and NFS (port 2049, NFSv4 mounts), which share nothing until you add a share. An NFS export has no password: every machine it names can read it.";
      };

      dockhand.enable = mkOption {
        type = types.bool;
        default = false;
        description = "Run Dockhand, a web interface for the Podman containers, on port 8073. Its login is off at first: until you turn it on under Settings, Authentication, anyone on the network who opens the page controls the machine. Free for personal use; businesses need a licence.";
      };

      jellyfin.enable = mkOption {
        type = types.bool;
        default = false;
        description = "Run Jellyfin, a media server, on port 8096, and answer the apps that look for it on the network (UDP port 7359). It has no login at first: until you finish the setup wizard, anyone on the network who opens the page can create the administrator. The administrator can read every file the jellyfin user can read and install plugins, which run as that user. Media must be readable by that user, which home directories are not. To transcode on a GPU, choose its acceleration under Dashboard, Playback.";
      };

      jellyfin.mediaMounts = mkOption {
        type = types.listOf (types.strMatching "/[A-Za-z0-9._/-]*[A-Za-z0-9._-]");
        default = [ ];
        example = [ "/mnt/nas-media" ];
        description = "Mount points Jellyfin's media is on, each a declared mount (such as a share in vexos.storage.remote) or a directory on one, or a directory in a pool of storage.zfs.pools (such as /tank/media). Jellyfin starts only once they are mounted, so it never scans an empty directory. While one cannot be mounted, such as with the NAS off, Jellyfin does not start, and it is not started again by itself: run `sudo systemctl start jellyfin` or reboot.";
      };

      nginx-proxy-manager.enable = mkOption {
        type = types.bool;
        default = false;
        description = "Run Nginx Proxy Manager, a reverse proxy with a web interface, on ports 80 and 443, with the interface on port 81. It has no login at first: until you create the administrator on port 81, anyone on the network who opens the page can create it and take over the proxy. The proxy can forward to any service on the machine, including one that listens only on the machine itself. The port of a stream stays closed until you open it in the firewall. It also uses port 3000, which the firewall keeps closed.";
      };

      ntfy.enable = mkOption {
        type = types.bool;
        default = false;
        description = "Run ntfy, a server for push notifications to phones and other programs, on port 2586. Publishing and subscribing need a login: admin with a password made at the first start, `sudo cat /var/lib/private/ntfy-sh/initial-password`. Add users and tokens with `sudo ntfy user` and `sudo ntfy token`. A database carried over from another install keeps its accounts and gets no new password; `sudo ntfy user add --role=admin admin` adds an administrator to it. It takes no file attachments. It speaks plain HTTP: put a reverse proxy with HTTPS in front of it before using it from outside your network; behind one, all clients share one rate limit. The iPhone app gets its messages late, as nothing is relayed through ntfy.sh.";
      };

      pihole.enable = mkOption {
        type = types.bool;
        default = false;
        description = "Run Pi-hole, a DNS server that blocks ads and trackers, on port 53, with a web interface on port 8053. Not together with AdGuard Home. The password is made at the first start: `sudo cat /var/lib/pihole/web-password.env`. It answers this machine and private network addresses. It asks Unbound when that is enabled, and Quad9 otherwise. Its settings come from VexOS and cannot be changed in the interface; lists and domains can. This machine and the others keep their DNS settings until you point them here (docs/dns.md).";
      };

      scrutiny.enable = mkOption {
        type = types.bool;
        default = false;
        description = "Run Scrutiny, a web interface for the health of the disks, on port 8078. It has no login: anyone on the network who opens the page sees the disks and their serial numbers, and can change the settings or remove a disk's history. It reads the disks daily as root, and turns smartd on.";
      };

      unbound.enable = mkOption {
        type = types.bool;
        default = false;
        description = "Run Unbound, a caching DNS resolver that asks the name servers itself and checks DNSSEC, on port 5335. It answers this machine and private network addresses. Nothing on this machine uses it by itself (docs/dns.md).";
      };

      uptime-kuma.enable = mkOption {
        type = types.bool;
        default = false;
        description = "Run Uptime Kuma, a monitor for websites and services with status pages, on port 3001. It has no login at first: until you create the administrator, anyone on the network who opens the page can create it. The administrator can check any address the machine reaches, including services that listen only on the machine itself.";
      };
    };

    user = {
      name = mkOption {
        type = userName;
        description = "Login name of the machine's primary user. Its password is set at install, not here.";
      };

      sshKeys = mkOption {
        # One key per entry: sshd's option takes single lines.
        type = types.listOf (
          types.strMatching "[^\n\r]+\n?" // { description = "non-empty single-line string"; }
        );
        default = [ ];
        description = "SSH public keys allowed to log in as the primary user.";
      };
    };
  };
}
