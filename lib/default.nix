# The only way a VexOS system is built (docs/adr/0002-one-build-path.md).
{
  nixpkgs,
  sops-nix,
  gliff,
  nix-flatpak,
  vextheater,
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

  # Each profile, and later each feature module, evaluated alone with core
  # (docs/adr/0011-layers-and-one-way-imports.md).
  isolationChecks =
    let
      profiles = lib.attrNames (
        lib.filterAttrs (_: type: type == "directory") (builtins.readDir ../profiles)
      );
      minimal = role: {
        version = schemaVersion;
        stateVersion = "26.11";
        hostName = "isolation";
        inherit role;
        user.name = "vex";
      };
    in
    lib.listToAttrs (
      map (role: {
        name = "isolation-profile-${role}";
        value =
          (mkVexosSystem {
            hardware = ../tests/stub-hardware.nix;
            state = minimal role;
          }).config.system.build.toplevel;
      }) profiles
    );

  # Check each GPU with display on and off on the server role. CI and
  # preflight evaluate drvPath, so a mismatch must fail during evaluation.
  gpuDisplayChecks =
    let
      system =
        gpu: display:
        (mkVexosSystem {
          hardware = ../tests/stub-hardware.nix;
          state = {
            version = schemaVersion;
            stateVersion = "26.11";
            hostName = "isolation";
            role = "server";
            inherit gpu display;
            user.name = "vex";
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
              state = {
                version = schemaVersion;
                stateVersion = "26.11";
                hostName = "isolation";
                role = "server";
                user.name = "vex";
              }
              // state;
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

  schema = import ./schema.nix { inherit lib schemaVersion; };
  optionDocs = import ./option-docs.nix { inherit lib; };
in
{
  inherit
    mkVexosSystem
    vexosModules
    fixtureSystems
    isolationChecks
    gpuDisplayChecks
    gliffUnlockChecks
    schema
    optionDocs
    ;
}
