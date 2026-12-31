# Options

Generated from `core/options.nix` by `scripts/ci/check-option-docs.sh --write`; do not edit by hand.
Each option is a key of `vexos.json`. A default is the one in `core/`; a role may set its own.

| Option | Type | Default | Description |
| --- | --- | --- | --- |
| `vexos.audit.enable` | `boolean` | `false` | Run the audit daemon (auditd), which records security events to /var/log/audit. Each role sets its own default: on for server, off for the others. Turning it off on a running machine stops the daemon at the next reboot. |
| `vexos.boot.device` | `null or string matching the pattern /.+\|nodev` | `null` | Disk the boot loader is installed to on BIOS machines, for example /dev/disk/by-id/…. Required when firmware is bios. |
| `vexos.boot.firmware` | `one of "uefi", "bios"` | `"uefi"` | Firmware the machine boots with. |
| `vexos.boot.loader` | `one of "limine", "grub"` | `"limine"` | Boot loader. GRUB is a fallback for BIOS machines only. |
| `vexos.display` | `boolean` | `true` | Whether the machine runs a desktop session. Desktop, htpc and ephemeral roles always do; a server can turn it off, and the GPU drivers then skip what only a display needs. |
| `vexos.flatpak.enable` | `boolean` | `true` | Manage Flatpak declaratively: Flathub, the default apps and the Craft app bundles. Only a machine with `display` on installs them. |
| `vexos.gliff.enable` | `boolean` | `true` | Install gliff, a remote desktop that connects over SSH. Only a machine with `display` on installs it. It unlocks a locked screen for the SSH user who connects, unless `ssh.passwordLogin` is on. |
| `vexos.gpu` | `one of "none", "amd", "nvidia", "intel"` | `"none"` | Graphics driver family. |
| `vexos.hardware.asus.batteryChargeLimit` | `integer between 20 and 100 (both inclusive)` | `100` | Highest battery charge in percent when hardware.asus.enable is set, applied at every boot. 100 means no limit; 80 suits a daily driver. |
| `vexos.hardware.asus.enable` | `boolean` | `false` | ASUS ROG/TUF laptop support: asusd, supergfxd, asusctl, keyboard lighting. Needs ASUS WMI/ACPI interfaces; leave off on ASUS desktop boards and in VMs. |
| `vexos.hardware.razer.enable` | `boolean` | `false` | Razer peripheral support: the OpenRazer driver and daemon for the primary user, and the Polychromatic GUI. |
| `vexos.hostName` | `string matching the pattern [a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?` | required | Network host name. |
| `vexos.htpc.cec.enable` | `boolean` | `false` | HTPC TV remote input over HDMI-CEC: the TV remote's arrows, Select, Back and Home control the launcher. Needs a CEC adapter such as a Pulse-Eight USB-CEC. Only the htpc role acts on it. |
| `vexos.htpc.gamepadHomeButton` | `boolean` | `false` | Map the gamepad Guide button to the launcher's home key. Only the htpc role acts on it. |
| `vexos.kernel` | `one of "latest", "lts"` | `"lts"` | Kernel track: newest mainline release, or nixpkgs' default long-term release. Each role sets its own default. |
| `vexos.locale` | `locale glibc supports in UTF-8` | `"en_US.UTF-8"` | System locale, for example en_US.UTF-8. Set at install. |
| `vexos.network.staticWired` | `null or (submodule)` | `null` | A static IPv4 address for the wired network. Null uses DHCP. The profile has no interface name, so it applies to any wired interface and survives a kernel renaming it. |
| `vexos.notify.ntfyUrl` | `null or non-empty string` | `null` | ntfy topic URL that system events (a failed nix-gc run, and any unit with an OnFailure=notify-failure@%n.service line) are posted to, for example https://ntfy.sh/<random-topic>. Null turns notifications off. |
| `vexos.notify.tokenFile` | `null or absolute path of a file outside /etc/nixos and /nix/store` | `null` | Absolute path of a file on the machine holding an ntfy access token, sent as a bearer token, for example /run/secrets/ntfy-token from sops (docs/adr/0007-no-personal-data-and-sops-secrets.md). The token never goes in vexos.json. |
| `vexos.nvidia.branch` | `one of "latest", "legacy_580"` | `"latest"` | NVIDIA driver branch when gpu is nvidia. latest is nixpkgs' stable driver branch and uses the open kernel modules, which need a Turing (RTX 20xx, GTX 16xx) or newer GPU. legacy_580 uses the closed modules and is required for Maxwell, Pascal and Volta GPUs. |
| `vexos.platform` | `one of "metal", "qemu"` | `"metal"` | What the system runs on: real hardware or a QEMU/KVM guest. |
| `vexos.role` | `one of "desktop", "htpc", "server"` | required | What the machine is for. Changing it means a reinstall. |
| `vexos.services.cockpit.enable` | `boolean` | `false` | Run Cockpit, a web interface for administering the machine, on port 9090, with the Navigator, File Sharing and Identities plugins. Anyone on the network who knows the name and password of an account with sudo controls the machine. Also starts Samba (port 445) and NFS (port 2049, NFSv4 mounts), which share nothing until you add a share. An NFS export has no password: every machine it names can read it. |
| `vexos.services.dockhand.enable` | `boolean` | `false` | Run Dockhand, a web interface for the Podman containers, on port 8073. Its login is off at first: until you turn it on under Settings, Authentication, anyone on the network who opens the page controls the machine. Free for personal use; businesses need a licence. |
| `vexos.services.jellyfin.enable` | `boolean` | `false` | Run Jellyfin, a media server, on port 8096, and answer the apps that look for it on the network (UDP port 7359). It has no login at first: until you finish the setup wizard, anyone on the network who opens the page can create the administrator. The administrator can read every file the jellyfin user can read and install plugins, which run as that user. Media must be readable by that user, which home directories are not. To transcode on a GPU, choose its acceleration under Dashboard, Playback. |
| `vexos.services.nginx-proxy-manager.enable` | `boolean` | `false` | Run Nginx Proxy Manager, a reverse proxy with a web interface, on ports 80 and 443, with the interface on port 81. It has no login at first: until you create the administrator on port 81, anyone on the network who opens the page can create it and take over the proxy. The proxy can forward to any service on the machine, including one that listens only on the machine itself. The port of a stream stays closed until you open it in the firewall. It also uses port 3000, which the firewall keeps closed. |
| `vexos.services.uptime-kuma.enable` | `boolean` | `false` | Run Uptime Kuma, a monitor for websites and services with status pages, on port 3001. It has no login at first: until you create the administrator, anyone on the network who opens the page can create it. The administrator can check any address the machine reaches, including services that listen only on the machine itself. |
| `vexos.ssh.passwordLogin` | `boolean` | `false` | Allow password login over SSH for the primary user. Off by default; root can never log in over SSH. While on, gliff leaves a locked screen locked. |
| `vexos.stateVersion` | `string matching the pattern [0-9]{2}\.[0-9]{2}` | required | NixOS release this machine was first installed with. Set once by the installer and never changed. |
| `vexos.storage.remote` | `list of (submodule)` | `[ ]` | NFS and CIFS shares to mount from another machine, such as a NAS. They mount on first use and never block boot. `vex remote-storage-attach-nfs` and `vex remote-storage-attach-cifs` add one. |
| `vexos.swap.enable` | `boolean` | `true` | An 8 GiB swap file at /var/lib/swapfile on top of the compressed RAM swap. Ignored in a QEMU guest, which never gets one. |
| `vexos.tailscale.enable` | `boolean` | `true` | Run the Tailscale daemon. Joining a tailnet is a one-time login with `vex setup-tailscale`. Routes other nodes advertise are never accepted. |
| `vexos.timeZone` | `null or string matching the pattern [^ ]+` | `null` | IANA time zone, for example Europe/Berlin. Null leaves it to be set on the running system with timedatectl. Set at install. |
| `vexos.user.name` | `login name matching the pattern [a-z_][a-z0-9_-]{0,30} that no system account has` | required | Login name of the machine's primary user. Its password is set at install, not here. |
| `vexos.user.sshKeys` | `list of non-empty single-line string` | `[ ]` | SSH public keys allowed to log in as the primary user. |
