# The only way a VexOS system is built (docs/adr/0002-one-build-path.md).
{
  nixpkgs,
  sops-nix,
  gliff,
  nix-flatpak,
  vextheater,
  vex-vpn,
}:
let
  inherit (nixpkgs) lib;

  schemaVersion = 2;

  # State file → the `vexos.*` option values it sets. `version` and `$schema`
  # describe the file itself, not the machine.
  stateModule = state: {
    assertions = [
      {
        assertion = (state.version or null) == schemaVersion;
        message = "vexos.json: version is ${
          toString (state.version or "missing")
        }, this VexOS reads version ${toString schemaVersion}. Run `vexctl migrate`.";
      }
    ];
    vexos = removeAttrs state [
      "version"
      "$schema"
    ];
  };

  # Every module a VexOS system is built from. `hostDir` is the machine's
  # /etc/nixos: hardware-configuration.nix, vexos.json, an optional
  # local.nix and an optional sops-encrypted secrets.yaml. The other arguments let CI pass fixtures directly. The profile
  # is chosen by `role`; core/options.nix rejects unknown roles.
  vexosModules =
    {
      hostDir ? null,
      hardware ? hostDir + "/hardware-configuration.nix",
      state ? lib.importJSON (hostDir + "/vexos.json"),
      extraModules ? [ ],
    }:
    let
      profile = ../profiles + "/${state.role or "missing-role"}";
      local = hostDir + "/local.nix";
      secrets = hostDir + "/secrets.yaml";
    in
    [
      ../core
      hardware
      (stateModule state)
      sops-nix.nixosModules.sops
      gliff.nixosModules.default
      nix-flatpak.nixosModules.nix-flatpak
      vextheater.nixosModules.default
      vex-vpn.nixosModules.default
    ]
    ++ lib.optional (hostDir != null && builtins.pathExists secrets) {
      sops.defaultSopsFile = secrets;
    }
    ++ lib.optional (builtins.pathExists profile) profile
    ++ lib.optional (hostDir != null && builtins.pathExists local) local
    ++ extraModules;

  # The VM tests use vexosModules with the same arguments; the platform line
  # is the only difference, because the test driver sets the platform itself.
  mkVexosSystem =
    args:
    lib.nixosSystem {
      modules = vexosModules args ++ [ { nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux"; } ];
    };

  # tests/fixtures/<name>/{vexos.json,hardware.nix} → nixosConfigurations.<name>
  fixtureSystems =
    dir:
    lib.mapAttrs (
      name: _:
      mkVexosSystem {
        hardware = dir + "/${name}/hardware.nix";
        state = lib.importJSON (dir + "/${name}/vexos.json");
      }
    ) (lib.filterAttrs (_: type: type == "directory") (builtins.readDir dir));

  # The smallest state file that builds, for the evaluation-only checks.
  minimalState = role: {
    version = schemaVersion;
    stateVersion = "26.11";
    hostName = "isolation";
    inherit role;
    user.name = "vex";
  };

  # The account names no primary user may take: every user a VexOS system
  # declares, over each role, GPU and platform with every switch on, so that a
  # feature turned on later finds its account name free.
  # scripts/ci/check-reserved-users.sh writes them to core/reserved-users.json.
  reservedUserNames =
    let
      options = (lib.evalModules { modules = [ ../core/options.nix ]; }).options.vexos;
      switches = lib.filter (o: o.type.name == "bool") (lib.collect lib.isOption options);
      allOn = lib.foldl' (on: o: lib.recursiveUpdate on (lib.setAttrByPath (lib.tail o.loc) true)) { } (
        switches
      );
      names =
        state:
        lib.attrNames
          (mkVexosSystem {
            hardware = ../tests/stub-hardware.nix;
            inherit state;
          }).config.users.users;
      states =
        lib.mapCartesianProduct
          (
            {
              role,
              gpu,
              platform,
            }:
            lib.recursiveUpdate allOn (minimalState role // { inherit gpu platform; })
          )
          {
            role = options.role.type.functor.payload.values;
            gpu = options.gpu.type.functor.payload.values;
            platform = options.platform.type.functor.payload.values;
          };
    in
    lib.subtractLists [ (minimalState "server").user.name ] (lib.unique (lib.concatMap names states));

  # Each profile, and later each feature module, evaluated alone with core
  # (docs/adr/0011-layers-and-one-way-imports.md).
  isolationChecks =
    let
      profiles = lib.attrNames (
        lib.filterAttrs (_: type: type == "directory") (builtins.readDir ../profiles)
      );
    in
    lib.listToAttrs (
      map (role: {
        name = "isolation-profile-${role}";
        value =
          (mkVexosSystem {
            hardware = ../tests/stub-hardware.nix;
            state = minimalState role;
          }).config.system.build.toplevel;
      }) profiles
    );

  # Check each GPU with display on and off on the server role. CI
  # evaluates drvPath, so a mismatch must fail during evaluation.
  gpuDisplayChecks =
    let
      system =
        gpu: display:
        (mkVexosSystem {
          hardware = ../tests/stub-hardware.nix;
          state = minimalState "server" // {
            inherit gpu display;
          };
        }).config;
      has = list: x: builtins.elem x list;
      # What each GPU module changes between display on and display off.
      probes = {
        amd = c: {
          "amdgpu in the initrd" = has c.boot.initrd.kernelModules "amdgpu";
          "LACT" = c.services.lact.enable;
        };
        nvidia = c: {
          "KMS modesetting" = c.hardware.nvidia.modesetting.enable;
        };
        intel = c: {
          "i915 in the initrd" = has c.boot.initrd.kernelModules "i915";
          "32-bit driver link" = c.systemd.tmpfiles.settings.graphics-driver."/run/opengl-driver-32" ? "L+";
          "32-bit iHD" = has (map lib.getName c.hardware.graphics.extraPackages32) "intel-media-driver";
        };
      };
      # What each GPU module keeps with no display.
      kept = {
        amd = c: c.environment.variables.AMD_VULKAN_ICD == "RADV";
        nvidia = c: has c.services.xserver.videoDrivers "nvidia";
        intel =
          c:
          has c.boot.kernelParams "i915.enable_guc=3"
          && lib.all (has (map lib.getName c.hardware.graphics.extraPackages)) [
            "intel-media-driver"
            "vpl-gpu-rt"
            "intel-compute-runtime"
          ];
      };
    in
    lib.mapAttrs' (
      gpu: probe:
      let
        on = system gpu true;
        off = system gpu false;
        wrong =
          lib.attrNames (lib.filterAttrs (_: v: !v) (probe on))
          ++ lib.attrNames (lib.filterAttrs (_: v: v) (probe off))
          ++ lib.optional (!kept.${gpu} off) "the headless basics";
      in
      lib.nameValuePair "gpu-display-${gpu}" (
        if wrong == [ ] then
          nixpkgs.legacyPackages.x86_64-linux.runCommand "gpu-display-${gpu}" { } "touch $out"
        else
          throw "gpu ${gpu}: wrong with display on or off: ${lib.concatStringsSep ", " wrong}"
      )
    ) probes;

  # Jellyfin can open the GPU, and its drivers are there, on every GPU with a
  # display and without one.
  jellyfinGpuChecks = lib.listToAttrs (
    map
      (
        { gpu, display }:
        let
          c =
            (mkVexosSystem {
              hardware = ../tests/stub-hardware.nix;
              state = minimalState "server" // {
                inherit gpu display;
                services.jellyfin.enable = true;
              };
            }).config;
          name = "jellyfin-gpu-${gpu}-${if display then "display" else "headless"}";
          ok =
            lib.all (g: lib.elem g c.users.users.jellyfin.extraGroups) [
              "render"
              "video"
            ]
            && (gpu == "none" || c.hardware.graphics.enable);
        in
        lib.nameValuePair name (
          if ok then
            builtins.seq c.system.build.toplevel.drvPath (
              nixpkgs.legacyPackages.x86_64-linux.runCommand name { } "touch $out"
            )
          else
            throw "${name}: Jellyfin lacks the GPU's groups or drivers"
        )
      )
      (
        lib.cartesianProduct {
          gpu = [
            "none"
            "amd"
            "nvidia"
            "intel"
          ];
          display = [
            true
            false
          ];
        }
      )
  );

  # gliff may unlock a locked screen only where SSH refuses passwords
  # (docs/adr/0024-gliff-remote-desktop.md). `want` is the unlock setting of a
  # system that builds, "refused" for one gliff's assertion stops, and null
  # without gliff.
  gliffUnlockChecks =
    let
      # A local.nix setting that beats core's own.
      local = lib.mkOverride 90;
      passwords.services.openssh.settings.PasswordAuthentication = local true;
      cases = {
        key-only.want = true;
        password = {
          state.ssh.passwordLogin = true;
          want = false;
        };
        local-password = {
          module = passwords;
          want = "refused";
        };
        local-password-unlock-off = {
          module = passwords // {
            programs.gliff.unlockLockedScreen = false;
          };
          want = false;
        };
        local-keyboard-interactive = {
          module.services.openssh.settings.KbdInteractiveAuthentication = local true;
          want = "refused";
        };
        disabled = {
          state.gliff.enable = false;
          want = null;
        };
        headless = {
          state.display = false;
          want = null;
        };
        # gliff installed by local.nix, past the VexOS setting.
        local-enable = {
          state = {
            gliff.enable = false;
            ssh.passwordLogin = true;
          };
          module.programs.gliff.enable = true;
          want = false;
        };
      };
      check =
        name:
        {
          state ? { },
          module ? { },
          want,
        }:
        let
          c =
            (mkVexosSystem {
              hardware = ../tests/stub-hardware.nix;
              state = minimalState "server" // state;
              extraModules = [ module ];
            }).config;
          refused = lib.any (a: !a.assertion && lib.hasPrefix "gliff " a.message) c.assertions;
          got =
            if !c.programs.gliff.enable then
              null
            else if refused then
              "refused"
            else
              c.programs.gliff.unlockLockedScreen;
        in
        lib.nameValuePair "gliff-unlock-${name}" (
          if got == want then
            nixpkgs.legacyPackages.x86_64-linux.runCommand "gliff-unlock-${name}" { } "touch $out"
          else
            throw "gliff unlock, ${name}: got ${builtins.toJSON got}, want ${builtins.toJSON want}"
        );
    in
    lib.mapAttrs' check cases;

  # Gaming composes with every GPU's 32-bit drivers and other roles' unfree
  # packages, allows no more than its own, and changes nothing while off
  # (docs/adr/0033-gaming.md).
  gamingChecks =
    let
      system =
        state:
        mkVexosSystem {
          hardware = ../tests/stub-hardware.nix;
          state = minimalState (state.role or "desktop") // state;
        };
      off = (system { gpu = "amd"; }).config;
      failed =
        name:
        { state, want }:
        let
          s = system (lib.recursiveUpdate { gaming.enable = true; } state);
          c = s.config;
          drivers = c.hardware.graphics;
          # A package gaming has no business allowing.
          stray = builtins.tryEval s.pkgs.unrar.outPath;
          wrong =
            lib.optional (!(drivers.enable32Bit && c.programs.steam.enable)) "no 32-bit Steam"
            ++ lib.optional (
              !(c.systemd.tmpfiles.settings.graphics-driver."/run/opengl-driver-32" ? "L+")
            ) "no 32-bit driver link"
            ++ lib.optional stray.success "another unfree package is allowed"
            ++ lib.optional (!want c) "the GPU's or role's own setup";
        in
        # Fails on a system that does not build, such as on a refused package.
        builtins.seq c.system.build.toplevel.drvPath wrong;
      flathub = [
        "net.lutris.Lutris"
        "com.vysp3r.ProtonPlus"
        "org.prismlauncher.PrismLauncher"
        "dev.vencord.Vesktop"
        "com.discordapp.Discord"
      ];
      declared = c: map (p: p.appId) c.services.flatpak.packages;
      cases = {
        amd = {
          state.gpu = "amd";
          want = c: c.services.lact.enable && lib.all (a: lib.elem a (declared c)) flathub;
        };
        nvidia = {
          state.gpu = "nvidia";
          want = c: c.hardware.nvidia.open;
        };
        nvidia-legacy = {
          state = {
            gpu = "nvidia";
            nvidia.branch = "legacy_580";
          };
          want = c: !c.hardware.nvidia.open;
        };
        intel = {
          state.gpu = "intel";
          want = c: lib.elem "intel-media-driver" (map lib.getName c.hardware.graphics.extraPackages32);
        };
        # The HTPC role allows unfree packages of its own.
        htpc-nvidia = {
          state = {
            role = "htpc";
            gpu = "nvidia";
          };
          want = c: lib.elem "nvidia-x11" c.nixpkgs.config.allowUnfreePackages;
        };
        no-flatpak = {
          state.flatpak.enable = false;
          want = c: !c.services.flatpak.enable;
        };
      };
      untouched = {
        "Steam is on" = off.programs.steam.enable;
        "a scheduler is loaded" = off.services.scx-loader.enable;
        "GameMode is on" = off.programs.gamemode.enable;
        "the 32-bit drivers are on" = off.hardware.graphics.enable32Bit;
        "the kernel is tuned" = lib.elem "preempt=full" off.boot.kernelParams;
        "unfree gaming packages are allowed" = lib.elem "steam" (
          off.nixpkgs.config.allowUnfreePackages or [ ]
        );
      };
      check =
        name: wrong:
        lib.nameValuePair "gaming-${name}" (
          if wrong == [ ] then
            nixpkgs.legacyPackages.x86_64-linux.runCommand "gaming-${name}" { } "touch $out"
          else
            throw "gaming, ${name}: ${lib.concatStringsSep ", " wrong}"
        );
    in
    lib.mapAttrs' (name: case: check name (failed name case)) cases
    // lib.listToAttrs [ (check "off" (lib.attrNames (lib.filterAttrs (_: v: v) untouched))) ];

  # The development feature: the toolchain on every machine, the graphical
  # tools only with a display, and nothing of it while off
  # (docs/adr/0034-development.md).
  developmentChecks =
    let
      system =
        state:
        mkVexosSystem {
          hardware = ../tests/stub-hardware.nix;
          state = minimalState (state.role or "desktop") // state;
        };
      toolchain = [
        "claude-code"
        "codex"
        "opencode"
        "nodejs"
        "rustup"
        "go"
        "photocraft-cli"
        "solidcraft-cli"
      ];
      graphical = [
        "vscodium"
        "t3code"
        "chatgpt-desktop"
        "opencode-desktop"
      ];
      flathub = [
        "io.github.pol_rivero.github-desktop-plus"
        "ai.storyteller.craft-anything"
      ];
      installed = c: map lib.getName c.environment.systemPackages;
      declared = c: map (p: p.appId) c.services.flatpak.packages;
      # The names of `wanted` that `have` holds, or lacks.
      present = have: wanted: lib.filter (n: lib.elem n have) wanted;
      absent = have: wanted: lib.subtractLists have wanted;
      failed =
        {
          state,
          gui,
          apps,
        }:
        let
          s = system (lib.recursiveUpdate { development.enable = true; } state);
          c = s.config;
          # A package development has no business allowing.
          stray = builtins.tryEval s.pkgs.unrar.outPath;
          wrong =
            map (n: "${n} is missing") (absent (installed c) toolchain)
            ++ (
              if gui then
                map (n: "${n} is missing") (absent (installed c) graphical)
              else
                map (n: "${n} is installed") (present (installed c) graphical)
            )
            ++ (
              if apps then
                map (n: "${n} is not declared") (absent (declared c) flathub)
              else
                map (n: "${n} is declared") (present (declared c) flathub)
            )
            ++ lib.optional stray.success "another unfree package is allowed";
        in
        # Fails on a system that does not build, such as on a refused package.
        builtins.seq c.system.build.toplevel.drvPath wrong;
      off = (system { }).config;
      check =
        name: wrong:
        lib.nameValuePair "development-${name}" (
          if wrong == [ ] then
            nixpkgs.legacyPackages.x86_64-linux.runCommand "development-${name}" { } "touch $out"
          else
            throw "development, ${name}: ${lib.concatStringsSep ", " wrong}"
        );
    in
    lib.mapAttrs' (name: case: check name (failed case)) {
      display = {
        state = { };
        gui = true;
        apps = true;
      };
      headless = {
        state = {
          role = "server";
          display = false;
        };
        gui = false;
        apps = false;
      };
      no-flatpak = {
        state.flatpak.enable = false;
        gui = true;
        apps = false;
      };
    }
    // lib.listToAttrs [
      (check "off" (
        map (n: "${n} is installed") (
          present (installed off) (lib.subtractLists [ "nodejs" ] toolchain ++ graphical)
        )
        ++ map (n: "${n} is declared") (present (declared off) flathub)
        ++ lib.optional (lib.elem "claude-code" (
          off.nixpkgs.config.allowUnfreePackages or [ ]
        )) "unfree development packages are allowed"
      ))
    ];

  # The virtualization feature: a libvirt host only where asked for, and never
  # on a plain desktop or a QEMU guest (docs/adr/0035-virtualization.md).
  virtualizationChecks =
    let
      system =
        state:
        (mkVexosSystem {
          hardware = ../tests/stub-hardware.nix;
          state = minimalState (state.role or "desktop") // state;
        }).config;
      failed =
        { state, on }:
        let
          c = system (lib.recursiveUpdate (lib.optionalAttrs on { virtualization.enable = true; }) state);
          groups = c.users.users.${c.vexos.user.name}.extraGroups;
          wanted = [
            {
              ok = c.virtualisation.libvirtd.enable == on;
              what = "libvirtd is ${if on then "off" else "on"}";
            }
            {
              ok = lib.elem "libvirtd" groups == on;
              what = "the primary user is ${if on then "not " else ""}in the libvirtd group";
            }
            {
              ok = !on || !c.systemd.services.virtchd.enable;
              what = "the Cloud Hypervisor daemon is not masked";
            }
            {
              ok = !c.virtualisation.virtualbox.host.enable && !c.virtualisation.xen.enable;
              what = "another hypervisor is enabled";
            }
          ];
          wrong = map (w: w.what) (lib.filter (w: !w.ok) wanted);
        in
        # Fails on a system that does not build.
        builtins.seq c.system.build.toplevel.drvPath wrong;
      check =
        name: case:
        let
          wrong = failed case;
        in
        lib.nameValuePair "virtualization-${name}" (
          if wrong == [ ] then
            nixpkgs.legacyPackages.x86_64-linux.runCommand "virtualization-${name}" { } "touch $out"
          else
            throw "virtualization, ${name}: ${lib.concatStringsSep ", " wrong}"
        );
    in
    lib.listToAttrs (
      lib.mapAttrsToList check {
        desktop = {
          state = { };
          on = true;
        };
        headless = {
          state = {
            role = "server";
            display = false;
          };
          on = true;
        };
        off-desktop = {
          state = { };
          on = false;
        };
        off-qemu-guest = {
          state.platform = "qemu";
          on = false;
        };
      }
    );

  # The 3D printing feature: the three applications and their app-grid entries
  # where asked for, and none of them otherwise (docs/adr/0036-print3d.md).
  print3dChecks =
    let
      system =
        state:
        (mkVexosSystem {
          hardware = ../tests/stub-hardware.nix;
          state = minimalState (state.role or "desktop") // state;
        }).config;
      apps = [
        "org.blender.Blender"
        "com.orcaslicer.OrcaSlicer"
        "io.tangencylabs.solidcraft"
      ];
      failed =
        { state, on }:
        let
          c = system (lib.recursiveUpdate (lib.optionalAttrs on { print3d.enable = true; }) state);
          declared = map (p: p.appId) c.services.flatpak.packages;
          folders = lib.concatMap (
            db: db.settings."org/gnome/desktop/app-folders/folders/Graphics".apps or [ ]
          ) c.programs.dconf.profiles.user.databases;
          wrong = lib.concatMap (
            app:
            lib.optional (lib.elem app declared != on) "${app} is ${if on then "not " else ""}declared"
            ++ lib.optional (
              lib.elem "${app}.desktop" folders != on
            ) "${app} is ${if on then "not " else ""}in the Graphics folder"
          ) apps;
        in
        # Fails on a system that does not build.
        builtins.seq c.system.build.toplevel.drvPath wrong;
      check =
        name: case:
        let
          wrong = failed case;
        in
        lib.nameValuePair "print3d-${name}" (
          if wrong == [ ] then
            nixpkgs.legacyPackages.x86_64-linux.runCommand "print3d-${name}" { } "touch $out"
          else
            throw "print3d, ${name}: ${lib.concatStringsSep ", " wrong}"
        );
    in
    lib.listToAttrs (
      lib.mapAttrsToList check {
        desktop = {
          state = { };
          on = true;
        };
        server-gui = {
          state.role = "server";
          on = true;
        };
        off = {
          state = { };
          on = false;
        };
      }
    );

  # The VPN feature: the units, the app only on a display, and the network
  # settings of a machine without it left alone (docs/adr/0037-vpn.md).
  vpnChecks =
    let
      system =
        state:
        (mkVexosSystem {
          hardware = ../tests/stub-hardware.nix;
          state = minimalState (state.role or "desktop") // state;
        }).config;
      failed =
        {
          state,
          on,
          app,
          killswitch,
        }:
        let
          c = system state;
          wrong =
            what: got: want:
            lib.optional (got != want) "${what} is ${builtins.toJSON got}";
          services = c.systemd.services;
        in
        # Fails on a system that does not build.
        builtins.seq c.system.build.toplevel.drvPath (
          wrong "the tunnel unit" (services ? vexos-vpn) on
          ++ wrong "the kill switch unit" (services ? vexos-killswitch) killswitch
          ++ wrong "the app" c.programs.vex-vpn.enable app
          # Tailscale loosens it too, so only a machine with the VPN is held to it.
          ++ lib.optional (
            on && c.networking.firewall.checkReversePath != "loose"
          ) "reverse-path filtering is strict"
        );
      check =
        name: case:
        let
          wrong = failed case;
        in
        lib.nameValuePair "vpn-${name}" (
          if wrong == [ ] then
            nixpkgs.legacyPackages.x86_64-linux.runCommand "vpn-${name}" { } "touch $out"
          else
            throw "vpn, ${name}: ${lib.concatStringsSep ", " wrong}"
        );
    in
    lib.listToAttrs (
      lib.mapAttrsToList check {
        desktop = {
          state.vpn.enable = true;
          on = true;
          app = true;
          killswitch = true;
        };
        headless = {
          state = {
            role = "server";
            display = false;
            vpn.enable = true;
          };
          on = true;
          app = false;
          killswitch = true;
        };
        no-killswitch = {
          state.vpn = {
            enable = true;
            killSwitch.mode = "off";
          };
          on = true;
          app = true;
          killswitch = false;
        };
        off = {
          state = { };
          on = false;
          app = false;
          killswitch = false;
        };
      }
    );

  # Every service at once, as far as they allow it: the two ad blockers both
  # serve DNS on port 53, so there is a set with each.
  serviceSets =
    let
      catalog =
        lib.attrNames
          (lib.evalModules { modules = [ ../core/options.nix ]; }).options.vexos.services;
    in
    map
      (
        without:
        lib.genAttrs (lib.remove without catalog) (_: {
          enable = true;
        })
      )
      [
        "pihole"
        "adguard"
      ];

  # Every service builds next to a desktop session, which configures some of the
  # same daemons, such as Samba for the file manager.
  serviceDisplayChecks =
    let
      build =
        services:
        (mkVexosSystem {
          hardware = ../tests/stub-hardware.nix;
          state = minimalState "server" // {
            inherit services;
          };
        }).config.system.build.toplevel.drvPath;
    in
    {
      services-display = builtins.deepSeq (map build serviceSets) (
        nixpkgs.legacyPackages.x86_64-linux.runCommand "services-display" { } "touch $out"
      );
    };

  # A share gid NixOS already uses goes to the group that owns it, and only a
  # free one gets the media group.
  shareGidChecks =
    let
      cases = {
        free = {
          gid = 3000;
          group = "media";
        };
        # A group every system declares.
        users = {
          gid = 100;
          group = "users";
        };
        # An id NixOS reserves for a service this system does not run.
        reserved = {
          gid = 71;
          group = "postgres";
        };
      };
      check =
        name:
        { gid, group }:
        let
          c =
            (mkVexosSystem {
              hardware = ../tests/stub-hardware.nix;
              state = minimalState "server" // {
                storage.remote = [
                  {
                    type = "nfs";
                    server = "nas";
                    export = "/x";
                    mountPoint = "/mnt/x";
                    inherit gid;
                  }
                ];
                services.jellyfin.enable = true;
              };
            }).config;
          owners = lib.attrNames (lib.filterAttrs (_: g: g.gid == gid) c.users.groups);
        in
        lib.nameValuePair "share-gid-${name}" (
          if
            owners == [ group ]
            # Jellyfin reads the share through `media` or `users` only.
            &&
              lib.elem group c.users.users.jellyfin.extraGroups == lib.elem group [
                "media"
                "users"
              ]
          then
            # Fails on a system that does not build.
            builtins.seq c.system.build.toplevel.drvPath (
              nixpkgs.legacyPackages.x86_64-linux.runCommand "share-gid-${name}" { } "touch $out"
            )
          else
            throw "share gid ${toString gid}: owned by ${builtins.toJSON owners}, want ${group}, with Jellyfin in ${builtins.toJSON c.users.users.jellyfin.extraGroups}"
        );
    in
    lib.mapAttrs' check cases;

  # Every service waits for the mounts its data is on or holds
  # (core/service-mounts.nix).
  serviceMountChecks =
    let
      systemWith =
        services: extraModules:
        (mkVexosSystem {
          hardware = ../tests/stub-hardware.nix;
          state = minimalState "server" // {
            inherit services;
          };
          inherit extraModules;
        }).config;
      system = systemWith (lib.head serviceSets);
      # A disk below each data directory.
      below = path: "${path}/disk";
      unorderedIn =
        services:
        let
          data = lib.attrValues (systemWith services [ ]).programs.vexosBackup.services;
          c = systemWith services [
            {
              fileSystems = lib.listToAttrs (
                map (path: {
                  name = below path;
                  value = {
                    device = "none";
                    fsType = "tmpfs";
                  };
                }) (lib.concatMap (s: s.paths) data)
              );
            }
          ];
        in
        lib.filter
          (
            { unit, path }:
            !(lib.elem path (
              lib.toList (
                c.systemd.services.${lib.removeSuffix ".service" unit}.unitConfig.RequiresMountsFor or [ ]
              )
            ))
          )
          (
            lib.concatMap (
              s:
              lib.cartesianProduct {
                unit = s.units;
                path = s.paths ++ map below s.paths;
              }
            ) data
          );
      unordered = lib.concatMap unorderedIn serviceSets;
      # A media mount is refused unless it is on a declared mount other than `/`.
      refuses =
        path:
        lib.any (a: !a.assertion && lib.hasInfix "mediaMounts" a.message)
          (system [
            {
              vexos.services.jellyfin.mediaMounts = [ path ];
              fileSystems."/mnt/media" = {
                device = "none";
                fsType = "tmpfs";
              };
            }
          ]).assertions;
      # A media mount in a ZFS pool, which is in no fileSystems.
      pool =
        path:
        system [
          {
            vexos.services.jellyfin.mediaMounts = [ path ];
            vexos.storage.zfs = {
              enable = true;
              hostId = "9f3c1a7e";
              pools = [ "tank" ];
            };
          }
        ];
      onPool = (pool "/tank/media").systemd.services.jellyfin;
      poolOk =
        lib.all (a: a.assertion) (pool "/tank/media").assertions
        && onPool.unitConfig.AssertPathIsMountPoint == [ "/tank" ]
        && lib.elem "zfs-mount.service" onPool.after
        && lib.elem "zfs-mount.service" onPool.requires
        && lib.any (a: !a.assertion && lib.hasInfix "mediaMounts" a.message) (pool "/tank2").assertions;
    in
    {
      service-mounts =
        if unordered != [ ] then
          throw "units that start without their data's mount: ${builtins.toJSON unordered}"
        else if !poolOk then
          throw "jellyfin.mediaMounts: a directory in a ZFS pool is refused, or does not wait for the pool"
        else if !(refuses "/mnt/mediA") || refuses "/mnt/media/films" then
          throw "jellyfin.mediaMounts: a path on no declared mount is accepted, or one on a mount refused"
        else
          nixpkgs.legacyPackages.x86_64-linux.runCommand "service-mounts" { } "touch $out";
    };

  # A secret file stays on the machine: the options refuse a path in the flake
  # or the Nix store, also when local.nix sets it
  # (docs/adr/0007-no-personal-data-and-sops-secrets.md).
  secretPathChecks =
    let
      accepts =
        setting: read: path:
        (builtins.tryEval (
          read
            (lib.evalModules {
              modules = [
                ../core/options.nix
                { vexos = setting path; }
              ];
            }).config.vexos
        )).success;
      options = {
        notify = accepts setToken (c: c.notify.tokenFile);
        remote-storage = accepts (setShare {
          type = "cifs";
          export = "x";
        }) (c: (builtins.head c.storage.remote).credentialsFile);
      };
      allowed = [
        "/run/secrets/ntfy"
        "/var/lib/vexos/nas"
        "/etc/nixos.pre-vexos-1/nas"
        "/var/lib/.hidden/nas"
      ];
      refused = [
        "relative/nas"
        "/etc/nixos"
        "/etc/nixos/nas"
        "/nix/store/x-nas"
        "/etc//nixos/nas"
        "/etc/./nixos/nas"
        "/var/../etc/nixos/nas"
        "/var/lib/vexos/"
      ];
      # A whole system reads the token path only while notifications are on.
      notifyOff = builtins.tryEval (
        (mkVexosSystem {
          hardware = ../tests/stub-hardware.nix;
          state = minimalState "server";
          extraModules = [ { vexos = setToken "/etc/nixos/ntfy"; } ];
        }).config.system.build.toplevel.drvPath
      );
      setToken = path: { notify.tokenFile = path; };
      # NFS ignores a credentials file, but a bad one is refused all the same.
      nfs = builtins.tryEval (
        (mkVexosSystem {
          hardware = ../tests/stub-hardware.nix;
          state = minimalState "server";
          extraModules = [
            {
              vexos = setShare {
                type = "nfs";
                export = "/x";
              } "/etc/nixos/nas";
            }
          ];
        }).config.system.build.toplevel.drvPath
      );
      setShare = share: path: {
        storage.remote = [
          (
            {
              server = "nas";
              mountPoint = "/mnt/x";
              credentialsFile = path;
            }
            // share
          )
        ];
      };
    in
    lib.mapAttrs' (
      name: accept:
      let
        wrong =
          lib.filter (p: !(accept p)) allowed
          ++ lib.filter accept refused
          ++ lib.optional (name == "notify" && notifyOff.success) "a system with notifications off"
          ++ lib.optional (name == "remote-storage" && nfs.success) "an NFS share";
      in
      lib.nameValuePair "secret-path-${name}" (
        if wrong == [ ] then
          nixpkgs.legacyPackages.x86_64-linux.runCommand "secret-path-${name}" { } "touch $out"
        else
          throw "secret path, ${name}: wrong for ${lib.concatStringsSep " " wrong}"
      )
    ) options;

  # What vexctl refuses, Nix refuses too: every state file in
  # tests/schema-invalid/ and tests/state-invalid/ hits a type error or a failed
  # assertion (docs/adr/0003-host-state-in-one-json-file.md).
  invalidStateChecks =
    let
      accepts =
        state:
        let
          c =
            (mkVexosSystem {
              hardware = ../tests/stub-hardware.nix;
              inherit state;
            }).config;
          result = builtins.tryEval (builtins.deepSeq c.vexos (lib.all (a: a.assertion) c.assertions));
        in
        result.success && result.value;
      cases =
        dir:
        lib.mapAttrs' (
          file: _: lib.nameValuePair "invalid-state-${lib.removeSuffix ".json" file}" (dir + "/${file}")
        ) (builtins.readDir dir);
      # Without this, a mistake in `accepts` would let every case pass.
      control = accepts (minimalState "server" // { display = false; });
    in
    lib.mapAttrs (
      name: file:
      if !control then
        throw "${name}: a valid headless server is refused"
      else if accepts (lib.importJSON file) then
        throw "${name}: Nix accepts this state file"
      else
        nixpkgs.legacyPackages.x86_64-linux.runCommand name { } "touch $out"
    ) (cases ../tests/schema-invalid // cases ../tests/state-invalid);

  schema = import ./schema.nix { inherit lib schemaVersion; };
  optionDocs = import ./option-docs.nix { inherit lib; };
in
{
  inherit
    mkVexosSystem
    vexosModules
    fixtureSystems
    reservedUserNames
    isolationChecks
    gpuDisplayChecks
    serviceDisplayChecks
    jellyfinGpuChecks
    gliffUnlockChecks
    gamingChecks
    developmentChecks
    virtualizationChecks
    print3dChecks
    vpnChecks
    shareGidChecks
    secretPathChecks
    serviceMountChecks
    invalidStateChecks
    schema
    optionDocs
    ;
}
