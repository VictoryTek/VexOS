# 0033. Gaming as one setting

Status: accepted

## Context

vexos-nix had a gaming feature toggle that installed the applications, the 32-bit graphics libraries and the kernel tuning together (`docs/parity.md` §7 and §4). VexOS has one state file, GPU modules switched by `gpu` and `display` ([ADR 0019-gpu-modules](0019-gpu-modules.md)) and narrow unfree allowances. This adds no role, flake input or service category.

## Decision

- `vexos.gaming.enable`, off by default, on any role with a display. `vex gaming-enable` and `vex gaming-disable` set it.
- `core/gaming.nix` holds the applications: Steam with Proton-GE, Remote Play and the gamescope session, GameMode with its GNOME indicator, gamescope, MangoHud, Wine staging, protontricks, umu, Ryubing, RetroArch with its free cores, WowUp, CurseForge (`pkgs/curseforge`, a pinned AppImage) and the Xbox controller drivers.
- Lutris, ProtonPlus, PrismLauncher, Vesktop and Discord come from Flathub through nix-flatpak ([ADR 0025](0025-declarative-flatpak.md)). With `flatpak.enable` off they are left out.
- `core/gaming-tuning.nix` holds the kernel side: full preemption, no split-lock detection, a raised `vm.max_map_count`, huge pages on request, systemd-oomd on the user and root slices, and the SCX LAVD scheduler through `scx-loader`.
- It allows the unfree packages it names (Steam, WowUp, CurseForge, the Xbox dongle firmware) through `allowUnfreePackages`, which adds to what the GPU and the role allow.
- Controllers are opened to the logged-in user by the udev rules Steam brings. There are no rules that give a group every input device, which would let any program of a member read the keyboard.
- GameMode changes no GPU settings. vexos-nix raised AMD GPUs to their high performance level on `gpu_device = 0`, which on a machine with two GPUs can be the wrong card; LACT sets that level by hand.
- gamescope has no `cap_sys_nice`: a capability wrapper fails inside Steam's sandbox.

## Consequences

- A gaming system is several gigabytes larger, and CI tests it in a job of its own.
- The CurseForge version is bumped by hand.
- nix-flatpak takes over a system-wide install of an app it declares, so turning gaming off uninstalls these apps, also one installed by hand before. Their data in `~/.var/app` and Steam's library stay.
- The Xbox dongle's driver blacklists `mt76x2u`, so a MediaTek MT7612U USB Wi-Fi adapter does not work. `hardware.xone.enable = false;` in `local.nix` brings it back.
- RetroArch cores that are not freely licensed are not installed.
- The primary user is in the `gamemode` group, which may change the CPU governor without a password.

## Enforced by

The `gaming-*` checks evaluate it on every GPU and driver branch, on the HTPC role and without Flatpak, and check that a system with it off has none of it. The `desktop-gaming` fixture is a system with an NVIDIA GPU, and `tests/schema-invalid/gaming-headless.json` refuses gaming without a display. `vm-gaming` boots a desktop with it, checks the tuning and the running scheduler, and starts the command-line tools. No test runs a game, uses a GPU or plugs in a controller.
