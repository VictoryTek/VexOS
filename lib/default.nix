# The only way a VexOS system is built (docs/adr/0002-one-build-path.md).
{ nixpkgs, sops-nix }:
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

  schema = import ./schema.nix { inherit lib schemaVersion; };
  optionDocs = import ./option-docs.nix { inherit lib; };
in
{
  inherit
    mkVexosSystem
    vexosModules
    fixtureSystems
    isolationChecks
    schema
    optionDocs
    ;
}
