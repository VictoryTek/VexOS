# Parity list

Everything vexos-nix offers, and what VexOS does with each item. This list defines "done" for the rebuild: every **keep** and **change** item works in VexOS, and every **drop** item is gone on purpose.

How to read it:

- **Keep**: ported with the same behaviour. Every item starts here.
- **Change**: kept, but its shape changes because of the redesign. The reason column says how.
- **Drop**: not ported.
- **Decide**: flagged for you. The reason column says why. Answer each one with keep, change or drop.

Paths are relative to the vexos-nix repo. Source: vexos-nix at `fc866e0` (2026-12-14).

## 1. Architecture

These follow from the redesign itself. Details go in the decision records.

| Item | Where | Proposal | Reason |
|---|---|---|---|
| 30 outputs (6 roles × 5 GPU options) | `flake.nix` `hostList`, `hosts/*.nix` | Change | Becomes settings: role, GPU, platform (metal/qemu/virtualbox), NVIDIA branch. One system per machine. |
| Three ways to build a system (`mkHost`, `mkBaseModule`, the wrapper's 6 builders) | `flake.nix`, `template/etc-nixos-flake.nix` | Change | One exported function, used by the wrapper and CI alike. |
| Per-machine side-files (`features.nix`, `server-services.nix`, `hostname.nix`, `bootloader.nix`, `host.nix`, `vm-platform.nix`, `user-override.nix`, `stateless-user-override.nix`, `kernel-install-override.nix`, `storage-pool.nix`, `storage-remote.nix`, `zfs-pools.nix`) | `/etc/nixos/*`, `template/features.nix`, `template/server-services.nix` | Change | One typed JSON state file. `local.nix` stays as the free-form escape hatch. |
| Impure reads of `/etc/nixos` during evaluation | `flake.nix` (`pathExists`) | Drop | Evaluation becomes pure. |
| Editing Nix files with sed | `just/lib.sh` (`nix_set`, `nix_is_set`), `scripts/configure-network.py` | Drop | `vexctl` writes the state file. |
| Wrapper self-healing and migration | `pkgs/vexos-update` (auto-heal), `just fix-flake`, `scripts/upgrade-wrapper.sh` | Drop | The new wrapper has no logic, so it needs no migrations. |
| Role switching in place, plus its cleanup code (orphan PhotoGIMP files, stale dconf locks, excluded Flatpaks) | `home-*.nix`, `configuration-*.nix` | Change | Switching role means reinstalling or starting from a clean user profile. |
| Hosts follow `main` daily | `update-flake-lock-daily.yml`, wrapper | Change | Hosts follow release tags. |
| Agent skills bundled in the OS repo | `files/agent-skills/`, `modules/agent-skills.nix` | Change | Skills move to the `skills` repo; the module that installs them stays. |

## 2. Roles

| Item | Where | Proposal | Reason |
|---|---|---|---|
| Desktop | `configuration-desktop.nix`, `home-desktop.nix` | Keep | |
| HTPC (VexTheater theater mode, Fire TV remote map, CEC) | `configuration-htpc.nix`, `home-htpc.nix`, `htpc-theater.nix`, `system-htpc.nix`, `packages-htpc.nix`, `gnome-htpc.nix` | Keep | |
| Server (GUI) | `configuration-server.nix`, `home-server.nix`, `gnome-server.nix` | Change | One server role with a `display` setting instead of two roles. |
| Headless server | `configuration-headless-server.nix`, `home-headless-server.nix` | Change | Merged into server (`display = false`). |
| Stateless | `configuration-stateless.nix`, `home-stateless.nix`, `impermanence.nix`, `stateless-disk.nix`, `nix-stateless.nix`, `vpn-stateless.nix`, `gnome-stateless.nix` | Decide | Described as security-focused, but has no disk encryption and an empty root password. Add LUKS (+TPM unlock) and keep "secure", or call it "ephemeral" and keep it as is? |
| Vanilla (stock NixOS baseline for restore) | `configuration-vanilla.nix`, `home-vanilla.nix`, `gpu/vanilla-vm.nix` | Decide | A plain NixOS install already serves as a restore baseline. It also differs between repo and installed builds (see section 11). Propose drop. |

## 3. Hardware and platform

| Item | Where | Proposal | Reason |
|---|---|---|---|
| AMD GPU (RADV, ROCm, LACT, `/opt/rocm` link) | `gpu/amd.nix` | Keep | |
| NVIDIA proprietary, open kernel modules | `gpu/nvidia.nix` | Keep | |
| NVIDIA legacy 580 branch | `hostList` `*-legacy580` outputs | Change | Becomes a setting, not separate outputs. |
| Intel (iHD, QSV, OpenCL) | `gpu/intel.nix` | Keep | |
| Headless GPU variants | `gpu/amd-headless.nix`, `gpu/nvidia-headless.nix`, `gpu/intel-headless.nix` | Change | One module per GPU, switched by the `display` setting. |
| Common graphics base (VA-API, Vulkan, ffmpeg-full) | `gpu.nix` | Keep | |
| QEMU/KVM guest (agent, SPICE, virtio, render-node warning) | `gpu/vm.nix` | Change | Becomes `platform = qemu`; the unrelated overrides (Steam, OpenRazer, ZFS off) move to the features they belong to. |
| VirtualBox guest additions + 6.18 kernel pin | `gpu/vm-guest-additions.nix` | Decide | Do you still run VirtualBox guests? The pin holds a guest on an older kernel. |
| ASUS ROG/TUF laptop support | `asus-opt.nix` | Keep | |
| Razer peripherals (OpenRazer, Polychromatic) | `razer.nix` | Keep | |
| Firmware boot-menu entries for other disks | `boot-discovery.nix` | Keep | |
| Bootloader: systemd-boot | `system.nix` | Keep | |
| Bootloader: GRUB for BIOS machines | `system.nix` | Keep | |
| Bootloader: Limine | `system.nix`, `just bootloader` | Decide | A third bootloader with its own migration recipe. In use anywhere? |

## 4. Base system

| Item | Where | Proposal | Reason |
|---|---|---|---|
| Kernel: latest | `system-latest-kernel.nix` | Keep | |
| Kernel: 6.12 LTS for server/htpc | `system-lts-kernel.nix` | Keep | |
| Kernel: custom OGC build, nightly bump, builder service, cache guard | `system-custom-kernel.nix`, `pkgs/kernels/`, `server/kernel-builder.nix`, `update-kernels-nightly.yml`, `just kernel` | Decide | Large moving part: a self-built kernel, a build server and update heuristics. Keep, or use a kernel someone else builds and caches? |
| Tuning: zram, sysctls, kyber scheduler, tmpfs `/tmp`, 8 GiB swapfile, btrfs scrub | `system.nix` | Keep | |
| No sleep/suspend on every role | `system-nosleep.nix` | Keep | |
| Gaming kernel tuning (SCX LAVD, THP, map count) | `system-gaming.nix` | Keep | |
| Nix settings, GC per role, post-GC cleanup | `nix.nix`, `nix-desktop.nix`, `nix-server.nix`, `nix-gc-cleanup.nix` | Keep | |
| Extra binary caches (Proxmox, Noctalia) | `nix-proxmox-cache.nix`, `nix-noctalia-cache.nix`, `flake.nix` `nixConfig` | Keep | Each follows its feature. |
| Attic and Harmonia cache client options | `nix.nix` (`vexos.attic`, `vexos.harmonia`) | Change | One cache choice (see section 7). |
| Primary user (`nimda`, uid 1000) | `users.nix` | Change | User name and password are collected by the installer, not hard-coded. |
| Locale and timezone | `locale.nix` | Change | Set by the installer. |
| Branding (Plymouth, logos, wallpapers, distro name) | `branding.nix`, `branding-display.nix`, `files/`, `wallpapers/` | Keep | |
| ntfy event notifications | `notify.nix` | Keep | |
| AppImage support | `appimage.nix` | Keep | |
| AppArmor baseline | `security.nix` | Keep | |
| fail2ban (desktop roles) | `security-desktop.nix` | Keep | |
| auditd ruleset (server) | `security-server.nix` | Keep | |
| Secrets: plaintext `/etc/nixos/secrets` + optional sops | `secrets.nix`, `secrets-sops.nix` | Change | sops-nix only, keyed from each host's SSH key. |

## 5. Networking

| Item | Where | Proposal | Reason |
|---|---|---|---|
| NetworkManager, resolved, Avahi, firewall | `network.nix` | Keep | |
| SSH server with password login on | `network.nix` | Change | Password login off; keys added by the installer. |
| Your personal SSH key installed on every host | `authorized_keys`, `network.nix` | Drop | Anyone installing VexOS would give that key access. Keys come from the installer or the state file. |
| Tailscale on every role | `network.nix`, `just setup-tailscale` | Change | A setting, on by default for your machines. |
| Static IP | `just static-ip` | Keep | |
| SMB/NFS share discovery in Files | `network-desktop.nix` | Keep | |
| Remote NAS mounts (NFS/CIFS) | `storage-remote.nix`, `scripts/attach-remote-storage.sh`, `scripts/detach-remote-storage.sh`, `scripts/list-remote-storage.sh`, `just remote-storage` | Keep | |
| PIA VPN + kill switch + vex-vpn GUI | `vpn.nix`, `pkgs/vexos-vpn`, `just vpn`, `just kill-switch`, `vex-vpn` input | Keep | |
| gliff remote desktop (on by default) | `gliff.nix`, `gliff` input | Keep | |

## 6. Desktop

| Item | Where | Proposal | Reason |
|---|---|---|---|
| GNOME + 11 shell extensions, per-role accent and dock | `gnome.nix`, `gnome-desktop.nix`, `home/gnome-common.nix` | Keep | |
| Desktop common (fonts, printing, Bluetooth, portals) | `desktop-common.nix` | Keep | |
| Desktop environment choice (gnome/cosmic/hyprland) | `desktop-environment.nix` | Change | Its choices follow the COSMIC and Hyprland decisions below; drops to GNOME only if both go. |
| COSMIC | `cosmic-desktop.nix` | Decide | Each extra desktop multiplies testing. Do you use it? |
| Hyprland + Noctalia shell + GDM greeter | `hyprland-desktop.nix`, `hyprland-greeter.nix`, `home/noctalia.nix`, `noctalia` input | Decide | Same question. |
| DankMaterialShell (installed but disabled) | `home/dank-material-shell.nix`, `dms` input | Drop | Kept only as a revert path; git already provides one. |
| Audio (PipeWire low-latency, Bluetooth codecs) | `audio.nix` | Keep | |
| Flatpak + Flathub + default app set | `flatpak.nix`, `flatpak-desktop.nix`, `gnome-flatpak-install.nix` | Change | Declarative Flatpak management (nix-flatpak) instead of hand-rolled install services. |
| Flatpak bundles from release assets (Craft apps) | `flatpak-bundles.nix`, `pkgs/craft-apps`, `update-craft-apps-daily.yml` | Keep | |
| GUI packages (GParted, LocalSend, Mission Center, mpv, JDK 21) | `packages-desktop.nix` | Keep | |
| CLI packages (just, btop, git, rsync, ghostty terminfo) | `packages-common.nix` | Keep | |
| Browsers: Brave Origin + extensions, LibreWolf, Tor Browser (stateless) | `pkgs/brave-origin`, `home/browser-extensions.nix`, `home/gnome-common-browser.nix`, `update-brave-origin-weekly-thursday.yml` | Keep | |
| PhotoGIMP | `home/photogimp.nix` | Decide | GIMP itself is excluded on most roles. Still used on desktop? |
| Shell setup (bash, direnv, CLI tools) | `home/bash-common.nix`, `home-*.nix` | Keep | |
| Desktop extras: GNOME Boxes, Popsicle, MarkText | `configuration-desktop.nix` | Keep | |

## 7. Optional features

| Item | Where | Proposal | Reason |
|---|---|---|---|
| Gaming (Steam, Proton-GE, GameMode, Gamescope, MangoHud, Wine, Lutris, ProtonPlus, PrismLauncher, RetroArch, Ryubing, CurseForge, WowUp, Discord/Vesktop) | `gaming.nix`, `gpu-gaming.nix`, `pkgs/curseforge` | Keep | |
| Development (VSCodium, Docker, Python/uv/ruff, Rust, Go, Node/bun/pnpm, TypeScript, gh, nil, AI CLIs, T3 Code, ChatGPT desktop, Craft CLIs) | `development.nix`, `pkgs/t3code`, `pkgs/chatgpt-desktop`, `pkgs/photocraft-cli`, `pkgs/solidcraft-cli`, `update-t3code-weekly-saturday.yml`, `update-chatgpt-desktop-weekly-sunday.yml` | Keep | |
| AI assistant (Claude Code taught VexOS, deny policy, diagnose) | `ai.nix`, `vexos-ai` input, `just agent`, `just diagnose`, `just ai-pick`, `just ai-crash-mute` | Keep | |
| Agent skills install | `agent-skills.nix`, `skills` input | Keep | See section 1 for where the skills live. |
| 3D printing (Blender, OrcaSlicer, SolidCraft) | `3d-print.nix` | Keep | |
| Virtualization (libvirtd, QEMU/KVM) | `virtualization.nix` | Keep | |
| Kiji privacy proxy | `pkgs/kiji-proxy`, `server/kiji-proxy.nix` | Keep | |
| yt-dlp with Node JS runtime | `pkgs/default.nix` overlay | Keep | |

## 8. Server services

Every module is opt-in (`vexos.server.<name>.enable`). Duplicates are grouped so you can pick one per category.

### Reverse proxy (pick one)

| Item | Where | Proposal | Reason |
|---|---|---|---|
| Caddy + `<service>.<host>.local` proxy layer | `server/caddy.nix`, `server/proxy.nix` | Keep | Proposed survivor: automatic HTTPS, already drives the proxy layer. |
| nginx | `server/nginx.nix` | Decide | Duplicate of Caddy. |
| Traefik | `server/traefik.nix` | Decide | Duplicate of Caddy. |
| Nginx Proxy Manager | `server/nginx-proxy-manager.nix` | Decide | Duplicate of Caddy. |

### DNS and ad blocking (pick one)

| Item | Where | Proposal | Reason |
|---|---|---|---|
| AdGuard Home | `server/adguard.nix` | Decide | Pick AdGuard or Pi-hole. |
| Pi-hole | `server/pihole.nix` | Decide | Pick AdGuard or Pi-hole. |
| Unbound | `server/unbound.nix` | Keep | Upstream resolver for whichever one stays. |

### Container runtime and UI (pick one each)

| Item | Where | Proposal | Reason |
|---|---|---|---|
| Docker | `server/docker.nix` | Decide | Pick Docker or Podman for all containers. |
| Podman | `server/podman.nix` | Decide | Same. |
| Portainer | `server/portainer.nix` | Decide | Four container UIs; pick one. |
| Dockhand | `server/dockhand.nix` | Decide | Same. |
| Arcane | `server/arcane.nix` | Decide | Same. |
| Cockpit + plugins (Navigator, File Sharing, Identities) | `server/cockpit.nix`, `pkgs/cockpit-navigator`, `pkgs/cockpit-file-sharing`, `pkgs/cockpit-identities` | Keep | Full server admin UI; more than a container UI. |

### Monitoring and logs

| Item | Where | Proposal | Reason |
|---|---|---|---|
| Prometheus + Alertmanager | `server/prometheus.nix`, `server/alertmanager.nix` | Decide | Five monitoring tools overlap. Proposed: Beszel + Uptime Kuma + Scrutiny. |
| Netdata | `server/netdata.nix` | Decide | Same. |
| Beszel | `server/beszel.nix`, `just beszel` | Keep | |
| Uptime Kuma | `server/uptime-kuma.nix` | Keep | |
| Scrutiny (disk health) | `server/scrutiny.nix` | Keep | |
| Fluent Bit | `server/fluent-bit.nix` | Drop | Broken: it requires Loki, which was removed on 2026-09-25. |

### Binary cache (pick one)

| Item | Where | Proposal | Reason |
|---|---|---|---|
| Harmonia | `server/harmonia.nix`, `just cache` | Keep | Serves the kernel builder. |
| Attic | `server/attic.nix`, `just cache` | Decide | Duplicate of Harmonia. |

### Media

| Item | Where | Proposal | Reason |
|---|---|---|---|
| Jellyfin | `server/jellyfin.nix` | Keep | |
| Plex + Plex Pass transcoding + backup/restore recipes | `server/plex.nix`, `just plex-pass`, `just backup-plex`, `just restore-plex` | Keep | |
| Tautulli | `server/tautulli.nix` | Keep | |
| Audiobookshelf | `server/audiobookshelf.nix` | Keep | |
| Seerr | `server/seerr.nix` | Keep | |
| Arr stack (SABnzbd, Sonarr, Radarr, Lidarr, Prowlarr) | `server/arr.nix` | Keep | |
| MediaManager | `server/mediamanager.nix` | Decide | Overlaps with the Arr stack + Seerr. |
| Sportarr | `server/sportarr.nix` | Keep | |
| Tdarr | `server/tdarr.nix` | Keep | |
| Bookshelf, Chaptarr, Listenarr | `server/bookshelf.nix`, `server/chaptarr.nix`, `server/listenarr.nix` | Decide | Three book/audiobook managers overlap each other and Audiobookshelf. |
| Grimmory | `server/grimmory.nix` | Keep | |

### Photos, files and documents

| Item | Where | Proposal | Reason |
|---|---|---|---|
| Immich | `server/immich.nix` | Keep | |
| PhotoPrism | `server/photoprism.nix` | Decide | Duplicate of Immich. |
| Nextcloud | `server/nextcloud.nix` | Keep | |
| Syncthing | `server/syncthing.nix` | Keep | |
| Joplin Server | `server/joplin.nix` | Keep | |
| Paperless-ngx | `server/paperless.nix` | Keep | |

### Everything else

| Item | Where | Proposal | Reason |
|---|---|---|---|
| Dashboards: VexBoard | `server/vexboard.nix`, `vexboard` input | Keep | |
| Dashboards: Homepage | `server/homepage.nix` | Decide | Duplicate of VexBoard. |
| Forgejo | `server/forgejo.nix` | Keep | |
| code-server | `server/code-server.nix` | Keep | |
| Vaultwarden | `server/vaultwarden.nix` | Keep | |
| Authelia | `server/authelia.nix` | Keep | |
| Headscale | `server/headscale.nix` | Keep | |
| Cloudflare DDNS | `server/cloudflare-ddns.nix` | Keep | |
| ntfy server | `server/ntfy.nix` | Keep | |
| SearXNG | `server/searxng.nix` | Keep | |
| UniFi Toolkit | `server/unifi-toolkit.nix` | Keep | |
| Zigbee2MQTT | `server/zigbee2mqtt.nix` | Keep | |
| PaperMC | `server/papermc.nix` | Keep | |
| Mealie | `server/mealie.nix` | Keep | |
| Wishlist | `server/wishlist.nix` | Keep | |
| Humidor | `server/humidor.nix` | Keep | |
| Home Registry | `server/home-registry.nix` | Keep | |
| Proxmox VE | `server/proxmox.nix`, `proxmox-nixos` input | Keep | |
| Restic backups + restore recipes | `server/backup.nix`, `just backup-now`, `just restore-service` | Keep | |
| Storage: ZFS | `zfs-server.nix`, `scripts/create-zfs-pool.sh`, `scripts/zfs-pool.sh`, `just zfs-pool` | Keep | |
| Storage: mergerfs + SnapRAID | `server/mergerfs.nix`, `server/snapraid.nix`, `server/nas.nix`, `scripts/create-mergerfs-pool.sh`, `scripts/mergerfs-pool.sh`, `just mergerfs-pool` | Keep | |
| NAS sync jobs | `server/nas-sync.nix`, `just nas-sync-status`, `just nas-sync-now` | Keep | |
| Shared helpers (DB dump timer, mount ordering) | `modules/lib/dump-timer.nix`, `modules/lib/storage-mount-ordering.nix` | Keep | |
| Service catalog and enable/disable | `just service`, `just secrets-init`, `lib/server-service-names.nix` | Change | Moves into `vexctl`; the name list stays generated from the option declarations. |
| Prune removed services from host files | `pkgs/vexos-prune-services` | Change | Becomes a `vexctl` state-file migration. |

## 9. Tooling and install

| Item | Where | Proposal | Reason |
|---|---|---|---|
| One-line installer (existing NixOS or live ISO, unattended flags, resume) | `scripts/install.sh`, `scripts/bare-metal-install.sh`, `scripts/lib/*`, `template/disko-layout.nix`, `disko` input | Change | Same experience, rebuilt on `vexctl` + disko for every role. |
| Migrate an existing system to stateless | `scripts/migrate-to-stateless.sh` | Decide | With reinstall-based role changes, is an in-place migration still needed? |
| Cache-aware update (stops before hours-long builds) | `pkgs/vexos-update`, `just update`, `just update-all` | Change | Moves into `vexctl`, with JSON output instead of text prefixes. |
| Config-only deploy | `pkgs/vexos-deploy`, `just deploy` | Change | Moves into `vexctl`. |
| `just` recipes: variant, switch, build, rebuild, rollback, rollforward, clean, reboot, shutdown, reset-defaults, set-hostname, ssh, rust-repair, upgrade-analysis | `justfile`, `just/system.just`, `just/admin.just` | Change | Same names, backed by `vexctl`. |
| Safe activation (no black screen on display-manager change) | `just/lib.sh` `activate_generation` | Keep | |
| Up (update GUI) | `up` input | Change | New version that talks to `vexctl`. |
| VexPortal (GUI for recipes) | `vexportal` input | Change | Same. |
| Legacy stack backup/restore scripts | `scripts/legacy-migration/` | Drop | One-time migration from an older layout. |
| Preflight checks | `scripts/preflight.sh` | Change | Replaced by the CI guards. |
| CI: evaluate all outputs | `.github/workflows/ci.yml` | Change | Build + cache + VM tests + guards. |
| GNOME boot test | `flake.nix` `checks.gnome-boot` | Keep | Extended to every role. |
| Automated bumps (flake lock daily/weekly, container images) | `update-flake-lock-daily.yml`, `update-flake-lock-weekly-monday.yml`, `update-container-images-weekly-wednesday.yml` | Keep | |
| GitLab mirror | `gitlab-mirror.yml` | Decide | Still needed for VexOS? |

## 10. Flake inputs

| Input | Proposal | Reason |
|---|---|---|
| nixpkgs, nixpkgs-unstable, home-manager, sops-nix, disko | Keep | |
| impermanence | Keep | Stateless. |
| up, vexportal, vextheater, vex-vpn, gliff, vexos-ai, vexboard, skills | Keep | Your own projects. |
| proxmox-nixos | Keep | |
| noctalia | Decide | Follows the Hyprland decision. |
| dms | Drop | Disabled. |

## 11. Known defects (do not carry over)

- `server/fluent-bit.nix` requires the removed Loki module, so enabling it fails evaluation.
- Installed vanilla systems get the full AMD/NVIDIA GPU modules (LACT, ROCm, proprietary driver) from the wrapper, while the repo's vanilla hosts load none.
- The wrapper passes `inputs` to some roles' builders and not others.
- The README lists five roles (there are six) and says GNOME comes from unstable (only nodejs and papermc do).
- vexos-nix `AGENTS.md` points to `GLOSSARY.md` and `docs/adr/`, which do not exist.
