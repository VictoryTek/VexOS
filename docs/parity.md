# Parity inventory

[Roadmap #8](https://github.com/VictoryTek/VexOS/issues/8) is complete when every **Keep** or **Change** works, every **Drop** is absent and every **Decide** has a recorded outcome. Source paths refer to [vexos-nix at fc866e0](https://github.com/VictoryTek/vexos-nix/tree/fc866e0). Section numbers are stable for the issue tracker.

**Delivered** means the checkout implements the stated behaviour. **Dropped** means deliberately excluded. **Pending** links to the issue for unfinished work or a decision. A delivered module can still need hardware verification or a compatible release. Record the fixture, VM or physical evidence when closing a gap. [#42](https://github.com/VictoryTek/VexOS/issues/42) tracks fleet verification and cutover.

See the [current options](options.md), [decision index](adr/README.md) and [test fixtures](../tests/fixtures/). A proposal alone does not establish delivery.

## 1. Architecture

[ADR 0002](adr/0002-one-build-path.md) defines the shared build path. The [template check](../scripts/ci/check-template.sh) compares the installed wrapper with each fixture.

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| 30 outputs (6 roles × 5 GPU options) | `flake.nix` `hostList`, `hosts/*.nix` | Change | Delivered | One system per machine, with independent role, GPU, platform, NVIDIA branch and kernel settings. |
| Three ways to build a system (`mkHost`, `mkBaseModule`, the wrapper's 6 builders) | `flake.nix`, `template/etc-nixos-flake.nix` | Change | Delivered | The wrapper and fixtures call `lib.mkVexosSystem` ([ADR 0002](adr/0002-one-build-path.md)). |
| Per-machine configuration files | `/etc/nixos/*`, `template/features.nix`, `template/server-services.nix` | Change | Delivered | `vexctl` manages `vexos.json`. The builder also reads hardware configuration and optional `local.nix`. See [migration inputs](#migration-inputs). |
| Import existing vexos-nix state | Installed wrapper | Change | Pending [#61](https://github.com/VictoryTek/VexOS/issues/61) | See [migration inputs](#migration-inputs). |
| Impure reads of `/etc/nixos` during evaluation | `flake.nix` (`pathExists`) | Drop | Dropped | Evaluation is pure. |
| Editing Nix files with sed | `just/lib.sh` (`nix_set`, `nix_is_set`), `scripts/configure-network.py` | Drop | Dropped | `vexctl` writes the state file. |
| Wrapper self-healing and migration | `pkgs/vexos-update` (auto-heal), `just fix-flake`, `scripts/upgrade-wrapper.sh` | Drop | Dropped | The new wrapper has no logic, so it needs no migrations. |
| Role switching in place, plus its cleanup code (orphan PhotoGIMP files, stale dconf locks, excluded Flatpaks) | `home-*.nix`, `configuration-*.nix` | Change | Delivered | Changing roles requires a reinstall. Changing a server’s `display` keeps its role. |
| Hosts follow `main` daily | `update-flake-lock-daily.yml`, wrapper | Change | Delivered | The wrapper pins a release tag. |
| Selection of published releases | Wrapper and updater | Change | Pending [#84](https://github.com/VictoryTek/VexOS/issues/84) | A tag alone does not establish publication. |
| Agent skills bundled in the OS repo | `files/agent-skills/`, `modules/agent-skills.nix` | Change | Pending [#94](https://github.com/VictoryTek/VexOS/issues/94) | The install module and source choice are pending. |

### Migration inputs

The [reference wrapper](https://github.com/VictoryTek/vexos-nix/blob/fc866e0/template/etc-nixos-flake.nix) loads different files by role. [ADR 0020](adr/0020-migration-from-vexos-nix.md) is a proposal. [#61](https://github.com/VictoryTek/VexOS/issues/61) must check subsequent wrapper changes, handle executable Nix modules explicitly and preview every setting as mapped, deliberately dropped or unmapped. Unresolved settings must stop unattended import unless explicitly acknowledged.

| Source on the machine | What [#61](https://github.com/VictoryTek/VexOS/issues/61) must account for |
|---|---|
| `vexos-variant`, `vm-platform.nix`, `kernel-install-override.nix`, `bootloader.nix` | Role, GPU and driver branch, platform, kernel and boot transition. |
| `hardware-configuration.nix`, `hardware-local.nix`, `local.nix` | Preserve hardware and compatible overrides. Distinguish ASUS laptop settings from desktop OpenRGB ([#46](https://github.com/VictoryTek/VexOS/issues/46)). |
| `hostname.nix`, `host.nix` | Keep the network name separate from the server’s ZFS identity (`networking.hostId`). |
| `features.nix`, `server-services.nix` | Map features and legacy service settings. Report absent or incompatible options, including old defaults. |
| Network profiles, `storage-remote.nix`, `storage-pool.nix`, `zfs-pools.nix` | Preserve network, remote mounts and pool configuration. |
| `user-override.nix`, `stateless-user-override.nix`, secrets and existing accounts | Resolve account changes, preserve user data, Flatpaks and dotfiles, and re-encrypt secrets with sops. Keep plaintext and password hashes out of state, reports and flake sources. |
| Original `system.stateVersion` | Preserve the machine’s value (`25.11` on reference hosts). Stop if unknown. |

The proposal requires a machine-readable report as well as the preview. The proposed in-place path covers Desktop, HTPC and both server modes. Headless becomes server with `display = false`. Stateless requires backup and a future Ephemeral reinstall. Vanilla has no supported import. Before cutover, [#61](https://github.com/VictoryTek/VexOS/issues/61) must rehearse recovery, boot an old generation and restore the backed-up configuration in a disposable VM.

## 2. Roles

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| Desktop | `configuration-desktop.nix`, `home-desktop.nix` | Keep | Delivered | [Desktop VM](../tests/vm/desktop.nix) checks the GNOME session and system defaults. |
| HTPC (VexTheater theater mode, Fire TV remote map, CEC) | `configuration-htpc.nix`, `home-htpc.nix`, `htpc-theater.nix`, `system-htpc.nix`, `packages-htpc.nix`, `gnome-htpc.nix` | Keep | Delivered | [HTPC VM](../tests/vm/htpc.nix) checks the session and launcher. CEC is opt-in. Intermittent session detection is tracked in [#115](https://github.com/VictoryTek/VexOS/issues/115). |
| Server (GUI) | `configuration-server.nix`, `home-server.nix`, `gnome-server.nix` | Change | Delivered | `role = server` defaults to a GNOME session. [Server VM](../tests/vm/server.nix) covers both modes. |
| Headless server | `configuration-headless-server.nix`, `home-headless-server.nix` | Change | Delivered | Set `display = false` on the server role ([ADR 0028](adr/0028-server-role.md)). |
| Stateless | `configuration-stateless.nix`, `home-stateless.nix`, `impermanence.nix`, `stateless-disk.nix`, `nix-stateless.nix`, `vpn-stateless.nix`, `gnome-stateless.nix` | Change | Pending [#28](https://github.com/VictoryTek/VexOS/issues/28) | Ephemeral is planned. The persistence list and access after a root wipe remain open. The target has locked root, sudo and no disk encryption. |
| Vanilla (stock NixOS baseline for restore) | `configuration-vanilla.nix`, `home-vanilla.nix`, `gpu/vanilla-vm.nix` | Drop | Dropped | A plain NixOS install already serves as a restore baseline. It also differs between repo and installed builds (see section 11). |

## 3. Hardware and platform

[ADR 0019-gpu-modules](adr/0019-gpu-modules.md) covers GPU families and display checks. [ADR 0019-boot-loader](adr/0019-boot-loader.md) describes the implemented boot choices and remains proposed.

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| AMD GPU (RADV, ROCm, LACT, `/opt/rocm` link) | `gpu/amd.nix` | Keep | Delivered | |
| NVIDIA proprietary, open kernel modules | `gpu/nvidia.nix` | Keep | Delivered | |
| NVIDIA legacy 580 branch | `hostList` `*-legacy580` outputs | Change | Delivered | `nvidia.branch = legacy_580` selects the closed modules. |
| Intel (iHD, QSV, OpenCL) | `gpu/intel.nix` | Keep | Delivered | |
| Headless GPU variants | `gpu/amd-headless.nix`, `gpu/nvidia-headless.nix`, `gpu/intel-headless.nix` | Change | Delivered | One module per GPU, switched by the `display` setting. |
| Common graphics base (VA-API, Vulkan, ffmpeg-full) | `gpu.nix` | Keep | Delivered | |
| QEMU/KVM guest (agent, SPICE, virtio) | `gpu/vm.nix` | Change | Delivered | `platform = qemu` enables the agent, SPICE and virtio. |
| Guest render-node warning | `gpu/vm.nix` | Decide | Pending [#8](https://github.com/VictoryTek/VexOS/issues/8) | Decide whether the warning is needed on QEMU. |
| VirtualBox guest additions + 6.18 kernel pin | `gpu/vm-guest-additions.nix` | Drop | Dropped | No VirtualBox guests; QEMU is the VM platform. |
| ASUS ROG/TUF laptop support | `asus-opt.nix` | Change | Delivered | Opt in with `hardware.asus.enable` on metal. |
| LampArray checks and desktop OpenRGB | `hardware-local.nix` | Decide | Pending [#46](https://github.com/VictoryTek/VexOS/issues/46) | Verify laptop lighting on hardware and decide desktop support. |
| Razer peripherals (OpenRazer, Polychromatic) | `razer.nix` | Change | Delivered | Opt in with `hardware.razer.enable` ([ADR 0021](adr/0021-vendor-hardware-opt-ins.md)). |
| Firmware boot-menu entries for other disks | `boot-discovery.nix` | Keep | Delivered | UEFI discovery runs at boot. The VM tests only the no-other-disk case. Verify a second disk during [#42](https://github.com/VictoryTek/VexOS/issues/42). |
| Bootloader: systemd-boot | `system.nix` | Drop | Dropped | Limine replaces it on UEFI. |
| Bootloader: GRUB for BIOS machines | `system.nix` | Change | Delivered | Kept as a BIOS fallback choice; Limine is the default. |
| Bootloader: Limine | `system.nix`, `just bootloader` | Change | Delivered | Default on UEFI and BIOS. BIOS requires `boot.device`. |

## 4. Base system

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| Kernel: latest | `system-latest-kernel.nix` | Change | Delivered | Desktop defaults to `kernel = latest`. |
| Kernel: 6.12 LTS for server/htpc | `system-lts-kernel.nix` | Change | Delivered | Server and HTPC default to `lts`, following nixpkgs’ `linuxPackages`. |
| Kernel: custom OGC build, nightly bump, builder service, cache guard | `system-custom-kernel.nix`, `pkgs/kernels/`, `server/kernel-builder.nix`, `update-kernels-nightly.yml`, `just kernel` | Drop | Dropped | Only the latest and LTS tracks are available. |
| Tuning: zram, sysctls, kyber scheduler, tmpfs `/tmp`, 8 GiB swapfile, btrfs scrub | `system.nix` | Keep | Delivered | The swap file defaults on for metal only. Scrub applies to a Btrfs root. |
| No sleep/suspend on every role | `system-nosleep.nix` | Keep | Delivered | |
| Gaming kernel tuning (SCX LAVD, THP, map count) | `system-gaming.nix` | Change | Delivered | Part of [`vexos.gaming.enable`](../core/gaming-tuning.nix): SCX LAVD through `scx-loader`, no boot-splash parameters ([ADR 0033](adr/0033-gaming.md)). |
| Nix settings, GC per role, post-GC cleanup | `nix.nix`, `nix-desktop.nix`, `nix-server.nix`, `nix-gc-cleanup.nix` | Change | Delivered | Two weeks of generations and journal on all roles. HTPC schedules maintenance for quiet hours. |
| Proxmox binary cache | `nix-proxmox-cache.nix` | Decide | Pending [#66](https://github.com/VictoryTek/VexOS/issues/66) | A feature-specific exception to [ADR 0015](adr/0015-no-hosted-binary-cache.md) requires a decision. |
| Noctalia binary cache | `nix-noctalia-cache.nix` | Drop | Dropped | Noctalia and Hyprland are excluded by ADR 0023. |
| Harmonia cache client | `nix.nix` | Change | Pending [#9](https://github.com/VictoryTek/VexOS/issues/9) | Only the official NixOS cache is configured. Harmonia signing and the client are pending. |
| Attic cache client | `nix.nix` | Drop | Dropped | Harmonia is the planned LAN cache. |
| Primary user (`nimda`, uid 1000) | `users.nix` | Change | Delivered | The installer asks for a name and password. No fixed personal account or UID. |
| Locale and timezone | `locale.nix` | Change | Delivered | `vexos.locale` and `vexos.timeZone`, set by the installer. |
| Branding (Plymouth, logos, wallpapers, distro name) | `branding.nix`, `branding-display.nix`, `files/`, `wallpapers/` | Keep | Delivered | |
| ntfy event notifications | `notify.nix` | Keep | Delivered | The notification client ships. |
| AppImage support | `appimage.nix` | Keep | Delivered | The desktop VM test checks the boot-time registrations. |
| AppArmor baseline | `security.nix` | Keep | Delivered | |
| fail2ban (desktop roles) | `security-desktop.nix` | Change | Delivered | All roles use the shared SSH jail and recidive ban. |
| auditd ruleset (server) | `security-server.nix` | Change | Delivered | Server enables auditd by default with no custom rules loaded ([ADR 0028](adr/0028-server-role.md)). |
| Secrets: plaintext `/etc/nixos/secrets` + optional sops | `secrets.nix`, `secrets-sops.nix` | Change | Delivered | sops-nix uses the host SSH key. State holds runtime paths only. [Secrets VM](../tests/vm/secrets.nix) checks decryption. |

## 5. Networking

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| NetworkManager, resolved, Avahi, firewall | `network.nix` | Keep | Delivered | |
| SSH server with password login on | `network.nix` | Change | Delivered | Password login is a setting (`vexos.ssh.passwordLogin`), off by default; the installer asks. Keys are added later through `user.sshKeys`. |
| Your personal SSH key installed on every host | `authorized_keys`, `network.nix` | Drop | Dropped | Anyone installing VexOS would give that key access. Keys come from the state file. |
| Tailscale on every role | `network.nix`, `just setup-tailscale` | Change | Delivered | `vexos.tailscale.enable` defaults to `true` on all roles. Join interactively with `vex setup-tailscale`. Advertised routes are refused ([ADR 0022](adr/0022-network-settings.md)). |
| Static IP | `just static-ip` | Change | Delivered | `network.staticWired` configures IPv4 with DHCP fallback. |
| SMB/NFS share discovery in Files | `network-desktop.nix` | Change | Delivered | With a display. SMB1 stays off. |
| Remote NAS mounts (NFS/CIFS) | `storage-remote.nix`, `scripts/attach-remote-storage.sh`, `scripts/detach-remote-storage.sh`, `scripts/list-remote-storage.sh`, `just remote-storage` | Change | Delivered | `storage.remote` declares automounts. CIFS credentials stay in a runtime file. |
| PIA VPN + kill switch + vex-vpn GUI | `vpn.nix`, `pkgs/vexos-vpn`, `just vpn`, `just kill-switch`, `vex-vpn` input | Change | Delivered | Opt-in `vpn.enable`; the app follows `display` ([ADR 0037](adr/0037-vpn.md)). The kill switch also covers established and forwarded traffic. Untried with a real PIA account. |
| gliff remote desktop (on by default) | `gliff.nix`, `gliff` input | Keep | Delivered | Requires a display. SSH password login disables automatic unlock ([ADR 0024](adr/0024-gliff-remote-desktop.md)). |

## 6. Desktop

The [GNOME baseline](adr/0023-gnome-desktop-baseline.md) and [package policies](adr/0026-desktop-packages-and-browsers.md) use system configuration without home-manager.

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| GNOME extensions, accent and dock | `gnome.nix`, `gnome-desktop.nix`, `home/gnome-common.nix` | Change | Delivered | System dconf sets ten extensions plus the indicator when Tailscale is enabled. Roles set the accent and dock. |
| Desktop microphone shortcut and mute on login | `gnome-desktop.nix` | Change | Delivered | GNOME's mic-mute action on `Super+\`; each input starts muted when first seen in a session ([microphone](microphone.md)). Push-to-talk in Discord and Vesktop is untested on real hardware ([#113](https://github.com/VictoryTek/VexOS/issues/113)). |
| Desktop common (fonts, printing, Bluetooth, portals) | `desktop-common.nix` | Keep | Delivered | Only with a display. HTPC disables printing. |
| Desktop environment choice (gnome/cosmic/hyprland) | `desktop-environment.nix` | Drop | Dropped | COSMIC and Hyprland are dropped, so GNOME is the only desktop and there is nothing to choose. |
| COSMIC | `cosmic-desktop.nix` | Drop | Dropped | Not used; each extra desktop multiplies testing. |
| Hyprland + Noctalia shell + GDM greeter | `hyprland-desktop.nix`, `hyprland-greeter.nix`, `home/noctalia.nix`, `noctalia` input | Drop | Dropped | Not used. |
| DankMaterialShell (installed but disabled) | `home/dank-material-shell.nix`, `dms` input | Drop | Dropped | Kept only as a revert path; git already provides one. |
| Audio (PipeWire low-latency, Bluetooth codecs) | `audio.nix` | Keep | Delivered | |
| Flatpak + Flathub + default app set | `flatpak.nix`, `flatpak-desktop.nix`, `gnome-flatpak-install.nix` | Change | Delivered | [ADR 0025](adr/0025-declarative-flatpak.md) uses nix-flatpak and leaves unmanaged apps alone. |
| Flatpak bundles from release assets (Craft apps) | `flatpak-bundles.nix`, `pkgs/craft-apps`, `update-craft-apps-daily.yml` | Keep | Delivered | Wordcraft, GridCraft, PdfCraft and PhotoCraft install by default. The daily workflow also pins craft-anything and SolidCraft, which development and 3D printing install. |
| GUI packages (GParted, LocalSend, Mission Center, mpv, JDK 21) | `packages-desktop.nix` | Keep | Delivered | |
| CLI packages (just, btop, git, rsync, ghostty terminfo) | `packages-common.nix` | Keep | Delivered | |
| Brave Origin, LibreWolf and extensions | `pkgs/brave-origin`, `home/browser-extensions.nix`, `home/gnome-common-browser.nix`, `update-brave-origin-weekly-thursday.yml` | Change | Delivered | System policies install extensions. Brave Origin is the default ([ADR 0026](adr/0026-desktop-packages-and-browsers.md)). |
| Tor Browser on Stateless and Brave vertical-tabs preset | Browser defaults | Drop | Dropped | Excluded by ADR 0026. |
| PhotoGIMP | `home/photogimp.nix` | Drop | Dropped | Not used. |
| Shell setup (bash, direnv, CLI tools) | `home/bash-common.nix`, `home-*.nix` | Keep | Delivered | |
| Desktop extras: GNOME Boxes, Popsicle, MarkText | `configuration-desktop.nix` | Keep | Delivered | |

## 7. Optional features

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| Gaming (Steam, Proton-GE, GameMode, Gamescope, MangoHud, Wine, Lutris, ProtonPlus, PrismLauncher, RetroArch, Ryubing, CurseForge, WowUp, Discord/Vesktop) | `gaming.nix`, `gpu-gaming.nix`, `pkgs/curseforge` | Change | Delivered | [`vexos.gaming.enable`](../core/gaming.nix) and `vex gaming-enable` ([ADR 0033](adr/0033-gaming.md)). No world-open input device rules, setuid override of bubblewrap, wineserver AppArmor profile, GameMode GPU settings, vkBasalt, Distrobox or duperemove. `vm-gaming` tests it; games, GPUs and controllers [need hardware](https://github.com/VictoryTek/VexOS/issues/42). |
| Development (VSCodium, Python/uv/ruff, Rust, Go, Node/bun/pnpm, TypeScript, gh, nil, AI CLIs, T3 Code, ChatGPT desktop, Craft CLIs) | `development.nix`, `pkgs/t3code`, `pkgs/chatgpt-desktop`, `pkgs/photocraft-cli`, `pkgs/solidcraft-cli`, `update-t3code-weekly-saturday.yml`, `update-chatgpt-desktop-weekly-sunday.yml` | Change | Delivered | [`vexos.development.enable`](../core/development.nix) and `vex development-enable` ([ADR 0034](adr/0034-development.md)). Podman instead of Docker, nixpkgs release packages instead of unstable ones, `nodejs` and `make` added; no `gh co` alias or `rust-repair`. `vm-development` tests it; the graphical apps are built, not opened. |
| AI assistant (Claude Code taught VexOS, deny policy, diagnose) | `ai.nix`, `vexos-ai` input, `just agent`, `just diagnose`, `just ai-pick`, `just ai-crash-mute` | Keep | Pending [#93](https://github.com/VictoryTek/VexOS/issues/93) | |
| Agent skills install | `agent-skills.nix`, `skills` input | Keep | Pending [#94](https://github.com/VictoryTek/VexOS/issues/94) | Installation from the separate skills project needs a source decision. |
| 3D printing (Blender, OrcaSlicer, SolidCraft) | `3d-print.nix` | Keep | Delivered | [`vexos.print3d.enable`](../core/print3d.nix) and `vex print3d-enable` ([ADR 0036](adr/0036-print3d.md)). The pre-0.25 SolidCraft app ID is not removed. The `print3d-*` checks test what is declared; no test installs or opens the apps. |
| Virtualization (libvirtd, QEMU/KVM) | `virtualization.nix` | Keep | Delivered | [`vexos.virtualization.enable`](../core/virtualization.nix) and `vex virtualization-enable` ([ADR 0035](adr/0035-virtualization.md)). The workarounds for the libvirtd sockets and the insecure Cloud Hypervisor are not carried over. `vm-virtualization` tests it. |
| Kiji privacy proxy | `pkgs/kiji-proxy`, `server/kiji-proxy.nix` | Keep | Pending [#97](https://github.com/VictoryTek/VexOS/issues/97) | |
| yt-dlp with Node JS runtime | `pkgs/default.nix` overlay | Keep | Delivered | [`core/packages.nix`](../core/packages.nix) installs `yt-dlp` on Node, and `mpv` uses it, on a machine with a display ([ADR 0026](adr/0026-desktop-packages-and-browsers.md)). No overlay: Deno stays out. `vm-desktop` and `vm-htpc` check it. |

## 8. Server services

The predecessor uses `vexos.server.<name>.enable`. [ADR 0017](adr/0017-service-catalog.md) defines `vexos.services.<name>.enable` in Nix and `services.<name>.enable` in JSON. The [schema](../schema/vexos.schema.json) lists the catalog. The server role enables no catalog services. Podman is shared infrastructure.

### Reverse proxy

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| Caddy + `<service>.<host>.local` proxy layer | `server/caddy.nix`, `server/proxy.nix` | Drop | Dropped | No generated proxy names; proxy hosts are set up in Nginx Proxy Manager. |
| nginx | `server/nginx.nix` | Drop | Dropped | Not used. |
| Traefik | `server/traefik.nix` | Drop | Dropped | Not used. |
| Nginx Proxy Manager | `server/nginx-proxy-manager.nix` | Keep | Delivered | Selected proxy. [`vexos.services.nginx-proxy-manager.enable`](../core/services/nginx-proxy-manager.nix): ports 80 and 443 (vexos-nix used 8881 and 8444), web interface on 81, no preset login. Its data is in `/var/lib/nginx-proxy-manager/`, not in named volumes. `vm-services` tests it. |

### DNS and ad blocking

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| AdGuard Home | `server/adguard.nix` | Keep | Delivered | [`vexos.services.adguard.enable`](../core/services/adguard.nix): DNS on 53 for the LAN (vexos-nix listened on loopback until told otherwise), web interface on 3080 with a generated password ([DNS](dns.md)). `vm-services` tests it. |
| Pi-hole | `server/pihole.nix` | Keep | Delivered | [`vexos.services.pihole.enable`](../core/services/pihole.nix): DNS on 53 for private networks, web interface on 8053 with a generated password, run by the NixOS modules; no container backend ([DNS](dns.md)). `vm-services` tests it. |
| Unbound | `server/unbound.nix` | Keep | Delivered | [`vexos.services.unbound.enable`](../core/services/unbound.nix): port 5335, upstream resolver for either, answers private networks only ([DNS](dns.md)). `vm-services` tests it. |

### Container runtime and UI

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| Docker | `server/docker.nix`, `development.nix` | Drop | Dropped | The runtime guard rejects Docker. [Moving Docker data](docker-migration.md) covers volumes and bind mounts; it needs a rehearsal in [#42](https://github.com/VictoryTek/VexOS/issues/42). |
| Podman | `server/podman.nix` | Change | Delivered | [Core](../core/containers.nix) enables Podman, the Docker-compatible command and socket on every role. Desktop and server VMs test it. Catalog services have their own rows. |
| Portainer | `server/portainer.nix` | Drop | Dropped | Not used. |
| Dockhand | `server/dockhand.nix` | Keep | Delivered | [`vexos.services.dockhand.enable`](../core/services/dockhand.nix): port 8073, login off until turned on in Dockhand. `vm-services` tests it. |
| Arcane | `server/arcane.nix` | Drop | Dropped | Not used. |
| Cockpit + plugins (Navigator, File Sharing, Identities) | `server/cockpit.nix`, `pkgs/cockpit-navigator`, `pkgs/cockpit-file-sharing`, `pkgs/cockpit-identities` | Keep | Delivered | [`vexos.services.cockpit.enable`](../core/services/cockpit/default.nix): port 9090, with Samba and NFS servers for File Sharing. Full server admin UI; more than a container UI. `vm-services` tests it. |

### Monitoring and logs

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| Prometheus + Alertmanager | `server/prometheus.nix`, `server/alertmanager.nix` | Drop | Dropped | Monitoring is planned around Beszel, Uptime Kuma and Scrutiny. |
| Netdata | `server/netdata.nix` | Drop | Dropped | Same. |
| Beszel | `server/beszel.nix`, `just beszel` | Keep | Pending [#34](https://github.com/VictoryTek/VexOS/issues/34) | |
| Uptime Kuma | `server/uptime-kuma.nix` | Keep | Delivered | [`vexos.services.uptime-kuma.enable`](../core/services/uptime-kuma.nix): port 3001, run by the NixOS module; the first visitor creates the administrator. `vm-services` tests it. |
| Scrutiny (disk health) | `server/scrutiny.nix` | Keep | Delivered | [`vexos.services.scrutiny.enable`](../core/services/scrutiny.nix): port 8078, no login, run by the NixOS module; InfluxDB answers only the machine, with secrets made on it, and smartd is always on with it. `vm-services` tests it with a made-up disk; [real disks need hardware](https://github.com/VictoryTek/VexOS/issues/42). |
| Fluent Bit | `server/fluent-bit.nix` | Drop | Dropped | Depends on a missing Loki module. |

### Binary cache

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| Harmonia | `server/harmonia.nix`, `just cache` | Keep | Pending [#34](https://github.com/VictoryTek/VexOS/issues/34) | Server work includes coordination with the signed client in [#9](https://github.com/VictoryTek/VexOS/issues/9). |
| Attic | `server/attic.nix`, `just cache` | Drop | Dropped | Duplicate of Harmonia. |

### Media

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| Jellyfin | `server/jellyfin.nix` | Keep | Delivered | [`vexos.services.jellyfin.enable`](../core/services/jellyfin.nix): port 8096 and discovery on UDP 7359, run by the NixOS module; it may use the GPU and reads the files of a NAS share whose group is `media` or `users`. No HTTPS or DLNA ports. `vm-services` tests it with CPU transcoding; [GPU transcoding needs real hardware](https://github.com/VictoryTek/VexOS/issues/42). |
| Plex + Plex Pass transcoding + backup/restore recipes | `server/plex.nix`, `just plex-pass`, `just backup-plex`, `just restore-plex` | Keep | Pending [#35](https://github.com/VictoryTek/VexOS/issues/35) | |
| Tautulli | `server/tautulli.nix` | Keep | Pending [#35](https://github.com/VictoryTek/VexOS/issues/35) | |
| Audiobookshelf | `server/audiobookshelf.nix` | Keep | Pending [#35](https://github.com/VictoryTek/VexOS/issues/35) | |
| Seerr | `server/seerr.nix` | Keep | Pending [#35](https://github.com/VictoryTek/VexOS/issues/35) | |
| Arr stack (SABnzbd, Sonarr, Radarr, Lidarr, Prowlarr) | `server/arr.nix` | Keep | Pending [#35](https://github.com/VictoryTek/VexOS/issues/35) | |
| Optional Arr components (qBittorrent, Bazarr, Maintainerr) | `server/arr.nix` | Decide | Pending [#8](https://github.com/VictoryTek/VexOS/issues/8) | These toggles exist at the reference revision. Their disposition is open beyond the [#35](https://github.com/VictoryTek/VexOS/issues/35) list. |
| MediaManager | `server/mediamanager.nix` | Drop | Dropped | Overlaps with the Arr stack + Seerr. |
| Sportarr | `server/sportarr.nix` | Keep | Pending [#35](https://github.com/VictoryTek/VexOS/issues/35) | |
| Tdarr | `server/tdarr.nix` | Keep | Pending [#35](https://github.com/VictoryTek/VexOS/issues/35) | |
| Bookshelf | `server/bookshelf.nix` | Keep | Pending [#35](https://github.com/VictoryTek/VexOS/issues/35) | |
| Chaptarr, Listenarr | `server/chaptarr.nix`, `server/listenarr.nix` | Drop | Dropped | Overlap Bookshelf and Audiobookshelf. |
| Grimmory | `server/grimmory.nix` | Keep | Pending [#35](https://github.com/VictoryTek/VexOS/issues/35) | |

### Photos, files and documents

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| Immich | `server/immich.nix` | Keep | Pending [#36](https://github.com/VictoryTek/VexOS/issues/36) | |
| PhotoPrism | `server/photoprism.nix` | Drop | Dropped | Duplicate of Immich. |
| Nextcloud | `server/nextcloud.nix` | Keep | Pending [#36](https://github.com/VictoryTek/VexOS/issues/36) | |
| Syncthing | `server/syncthing.nix` | Keep | Pending [#36](https://github.com/VictoryTek/VexOS/issues/36) | |
| Joplin Server | `server/joplin.nix` | Keep | Pending [#36](https://github.com/VictoryTek/VexOS/issues/36) | |
| Paperless-ngx | `server/paperless.nix` | Keep | Pending [#36](https://github.com/VictoryTek/VexOS/issues/36) | |

### Everything else

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| Dashboards: VexBoard | `server/vexboard.nix`, `vexboard` input | Keep | Pending [#38](https://github.com/VictoryTek/VexOS/issues/38) | |
| Dashboards: Homepage | `server/homepage.nix` | Drop | Dropped | Duplicate of VexBoard. |
| Forgejo | `server/forgejo.nix` | Keep | Pending [#37](https://github.com/VictoryTek/VexOS/issues/37) | |
| code-server | `server/code-server.nix` | Keep | Pending [#37](https://github.com/VictoryTek/VexOS/issues/37) | |
| Vaultwarden | `server/vaultwarden.nix` | Keep | Pending [#37](https://github.com/VictoryTek/VexOS/issues/37) | |
| Authelia | `server/authelia.nix` | Keep | Pending [#37](https://github.com/VictoryTek/VexOS/issues/37) | |
| Headscale | `server/headscale.nix` | Keep | Pending [#37](https://github.com/VictoryTek/VexOS/issues/37) | |
| Cloudflare DDNS | `server/cloudflare-ddns.nix` | Keep | Pending [#37](https://github.com/VictoryTek/VexOS/issues/37) | |
| ntfy server | `server/ntfy.nix` | Keep | Delivered | [`vexos.services.ntfy.enable`](../core/services/ntfy.nix): port 2586, deny by default with an `admin` password made on the machine. Not set to run behind a proxy. `vm-services` tests it. |
| SearXNG | `server/searxng.nix` | Keep | Pending [#37](https://github.com/VictoryTek/VexOS/issues/37) | |
| UniFi Toolkit | `server/unifi-toolkit.nix` | Keep | Pending [#37](https://github.com/VictoryTek/VexOS/issues/37) | |
| Zigbee2MQTT | `server/zigbee2mqtt.nix` | Keep | Pending [#38](https://github.com/VictoryTek/VexOS/issues/38) | |
| PaperMC | `server/papermc.nix` | Keep | Pending [#38](https://github.com/VictoryTek/VexOS/issues/38) | |
| Mealie | `server/mealie.nix` | Keep | Pending [#38](https://github.com/VictoryTek/VexOS/issues/38) | |
| Wishlist | `server/wishlist.nix` | Keep | Pending [#38](https://github.com/VictoryTek/VexOS/issues/38) | |
| Humidor | `server/humidor.nix` | Keep | Pending [#38](https://github.com/VictoryTek/VexOS/issues/38) | |
| Home Registry | `server/home-registry.nix` | Keep | Pending [#38](https://github.com/VictoryTek/VexOS/issues/38) | |
| Proxmox VE | `server/proxmox.nix`, `proxmox-nixos` input | Keep | Pending [#38](https://github.com/VictoryTek/VexOS/issues/38) | |
| Restic backups + restore recipes | `server/backup.nix`, `just backup-now`, `just restore-service` | Keep | Delivered | `vexos.backup.*` and `vex backup-now`, `restore-service` ([ADR 0029](adr/0029-restic-backups.md)). No `extraPaths`, excludes or PostgreSQL dump. |
| Storage: ZFS | `zfs-server.nix`, `scripts/create-zfs-pool.sh`, `scripts/zfs-pool.sh`, `just zfs-pool` | Keep | Delivered | `vexos.storage.zfs.*` on any role and `vex zfs-*` recipes, [ADR 0030](adr/0030-zfs-pools.md); [ZFS VM](../tests/vm/zfs.nix). No forced LTS kernel or swap change. Proxmox registration belongs to [#38](https://github.com/VictoryTek/VexOS/issues/38). |
| Storage: mergerfs + SnapRAID | `server/mergerfs.nix`, `server/snapraid.nix`, `server/nas.nix`, `scripts/create-mergerfs-pool.sh`, `scripts/mergerfs-pool.sh`, `just mergerfs-pool` | Keep | Delivered | [`vexos.storage.mergerfs`](../core/mergerfs.nix) and the `vex mergerfs-*` and `vex snapraid-*` recipes ([ADR 0031](adr/0031-mergerfs-snapraid.md)); NAS management is `vexos.services.cockpit`. No `nas.enable` or backend setting. `vm-mergerfs` tests it; real disks [need hardware](https://github.com/VictoryTek/VexOS/issues/42). |
| NAS sync jobs | `server/nas-sync.nix`, `just nas-sync-status`, `just nas-sync-now` | Keep | Delivered | [`vexos.storage.nasSync`](../core/nas-sync.nix) with `vex nas-sync-status` and `vex nas-sync-now` ([ADR 0032](adr/0032-nas-sync-jobs.md)). Mounts come from the paths, not a `mediaMounts` list. `vm-nas-sync` tests it. |
| Shared helpers (DB dump timer, mount ordering) | `modules/lib/dump-timer.nix`, `modules/lib/storage-mount-ordering.nix` | Change | Delivered | No dump timer: a backup stops the service's database with it ([ADR 0029](adr/0029-restic-backups.md)). A service waits for its data's mounts, and `vexos.services.jellyfin.mediaMounts` for its media's. |
| Service catalog and enable/disable | `just service`, `just secrets-init`, `lib/server-service-names.nix` | Change | Delivered | The CLI reads the schema. Tests exercise the commands with a sample catalog. |
| Prune removed services from host files | `pkgs/vexos-prune-services` | Change | Delivered | The v1 to v2 migration prunes the names listed in ADR 0017. Unknown names fail validation. |

## 9. Tooling and install

[ADR 0018](adr/0018-installer.md) describes two implemented modes. The ISO path partitions a chosen disk. Installed-NixOS mode keeps the hardware configuration, backs up other configuration, explicitly locks root and builds fresh state from answers without formatting.

**Check account access before activation.** NixOS removes accounts declared by the old configuration if the new one omits them. The installer does **not** import vexos-nix settings or preserve the original state version automatically. See [#61](https://github.com/VictoryTek/VexOS/issues/61) before attempting cutover.

| Item | Predecessor source | Decision | Status | VexOS behaviour or remaining work |
|---|---|---|---|---|
| One-line installer (existing NixOS or live ISO, unattended flags, resume) | `scripts/install.sh`, `scripts/bare-metal-install.sh`, `scripts/lib/*`, `template/disko-layout.nix`, `disko` input | Change | Pending [#85](https://github.com/VictoryTek/VexOS/issues/85) | The checkout provides both modes, unattended answers and ISO resume. The [installer VM](../tests/vm/installer.nix) substitutes the checkout. Tag `v0.1.0` lacks the installer output. |
| Migrate an existing system to stateless | `scripts/migrate-to-stateless.sh` | Drop | Dropped | Role changes are reinstalls. |
| Cache-aware update (stops before hours-long builds) | `pkgs/vexos-update`, `just update`, `just update-all` | Change | Delivered | `vexctl update` and `update-all` check build cost and report blocked updates in JSON. |
| Release-to-release migration and reboot | Updater | Change | Delivered | `vexctl update` migrates the state with the target release's tool; the [updater VM](../tests/vm/update.nix) updates, reboots and rolls back ([ADR 0009](adr/0009-ci-builds-and-tests.md)). |
| Config-only deploy | `pkgs/vexos-deploy`, `just deploy` | Drop | Dropped | A release-pinned host updates through `update` (ADR 0016). |
| `just` recipes: switch, build, rebuild, rollback, rollforward, clean, reboot, shutdown, set-hostname, ssh, variant, upgrade-analysis, reset-defaults, rust-repair | `justfile`, `just/system.just`, `just/admin.just` | Change | Delivered | `vex <recipe>` runs one command. `status` replaces `variant`. See [ADR 0016](adr/0016-vex-recipes.md) for retired recipes and module fragments. |
| Safe activation (no black screen on display-manager change) | `just/lib.sh` `activate_generation` | Keep | Delivered | A display manager change defers activation until reboot. |
| Up (update GUI) | `up` input | Change | Pending [#40](https://github.com/VictoryTek/VexOS/issues/40) | Needs a compatible release using the vexctl JSON contract. |
| VexPortal (GUI for recipes) | `vexportal` input | Change | Pending [#40](https://github.com/VictoryTek/VexOS/issues/40) | Needs a compatible release using the vexctl JSON contract. |
| Legacy stack backup/restore scripts | `scripts/legacy-migration/` | Drop | Dropped | One-time migration from an older layout. |
| Preflight checks | `scripts/preflight.sh` | Change | Delivered | [Preflight](../scripts/preflight.sh) and CI share one check script; [docs/ci.md](ci.md) lists the CI-only gates. |
| CI: evaluate all outputs | `.github/workflows/ci.yml` | Change | Delivered | Fixture evaluation, builds, guards and VM jobs run in CI. Cache publication is pending [#9](https://github.com/VictoryTek/VexOS/issues/9). |
| GNOME boot test | `flake.nix` `checks.gnome-boot` | Keep | Delivered | Desktop, HTPC and server have VM tests. See §2. |
| Automated bumps (flake lock daily/weekly, container images) | `update-flake-lock-daily.yml`, `update-flake-lock-weekly-monday.yml`, `update-container-images-weekly-wednesday.yml` | Keep | Pending [#41](https://github.com/VictoryTek/VexOS/issues/41) | |
| GitLab mirror | `gitlab-mirror.yml` | Drop | Dropped | No mirror workflow. |

## 10. Flake inputs

The six direct inputs in [flake.nix](../flake.nix) are listed first. Adding any input requires a decision record. A pending integration does not imply approval of its predecessor’s input.

| Input | Decision | Status | Use or open question |
|---|---|---|---|
| `nixpkgs` | Keep | Delivered | NixOS 26.11 release branch (ADR 0002). |
| `sops-nix` | Keep | Delivered | Host secrets (ADR 0007). |
| `gliff` | Keep | Delivered | Remote desktop (ADR 0024). |
| `nix-flatpak` | Change | Delivered | Declarative application management (ADR 0025). |
| `vextheater` | Keep | Delivered | HTPC launcher (ADR 0027). Pin update tracked by [#116](https://github.com/VictoryTek/VexOS/issues/116). |
| `vex-vpn` | Keep | Delivered | VPN app ([ADR 0037](adr/0037-vpn.md)). |
| `disko` | Change | Delivered | The installer uses the package from nixpkgs (ADR 0018). |
| `home-manager` | Drop | Dropped | System dconf and NixOS modules cover user settings (ADRs 0023 and 0026). |
| `noctalia`, `dms` | Drop | Dropped | GNOME is the sole desktop (ADR 0023). |
| `nixpkgs-unstable` | Decide | Pending [#8](https://github.com/VictoryTek/VexOS/issues/8) | Absent. Reassess the need for a second package set with PaperMC ([#38](https://github.com/VictoryTek/VexOS/issues/38)); development does without one ([ADR 0034](adr/0034-development.md)). |
| `impermanence` | Decide | Pending [#28](https://github.com/VictoryTek/VexOS/issues/28) | Ephemeral persistence. |
| `up`, `vexportal` | Decide | Pending [#40](https://github.com/VictoryTek/VexOS/issues/40) | Compatible GUI releases. |
| `vexos-ai` | Decide | Pending [#93](https://github.com/VictoryTek/VexOS/issues/93) | Assistant and diagnostics. |
| `skills` | Decide | Pending [#94](https://github.com/VictoryTek/VexOS/issues/94) | Agent skills source. |
| `vexboard`, `proxmox-nixos` | Decide | Pending [#38](https://github.com/VictoryTek/VexOS/issues/38) | Server integrations. Proxmox cache policy is separate ([#66](https://github.com/VictoryTek/VexOS/issues/66)). |

## 11. Known defects (do not carry over)

- `server/fluent-bit.nix` requires the removed Loki module, so enabling it fails evaluation.
- Installed vanilla systems get the full AMD/NVIDIA GPU modules (LACT, ROCm, proprietary driver) from the wrapper, while the repo's vanilla hosts load none.
- The wrapper passes `inputs` to some roles' builders and not others.
- The README lists five roles (there are six) and says GNOME comes from unstable (only nodejs and papermc do).
- vexos-nix `AGENTS.md` points to `GLOSSARY.md` and `docs/adr/`, which do not exist.
