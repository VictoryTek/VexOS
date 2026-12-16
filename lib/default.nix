# The only way a VexOS system is built (docs/adr/0002-one-build-path.md).
{ nixpkgs }:
let
  inherit (nixpkgs) lib;

  schemaVersion = 1;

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

  # Every module a system with this state is built from. The profile is
  # chosen by `role` before evaluation; core/options.nix rejects unknown roles.
  vexosModules =
    {
      hardware,
      state,
      extraModules ? [ ],
    }:
    let
      profile = ../profiles + "/${state.role or "missing-role"}";
    in
    [
      ../core
      hardware
      (stateModule state)
    ]
    ++ lib.optional (builtins.pathExists profile) profile
    ++ extraModules;

  # `hostDir` is the machine's /etc/nixos: hardware-configuration.nix,
  # vexos.json and an optional local.nix. The other arguments let CI pass
  # fixtures directly.
  mkVexosSystem =
    {
      hostDir ? null,
      hardware ? hostDir + "/hardware-configuration.nix",
      state ? lib.importJSON (hostDir + "/vexos.json"),
      extraModules ? [ ],
    }:
    let
      local = hostDir + "/local.nix";
      hasLocal = hostDir != null && builtins.pathExists local;
    in
    lib.nixosSystem {
      modules =
        vexosModules {
          inherit hardware state;
          extraModules = extraModules ++ lib.optional hasLocal local;
        }
        # Test VMs get their platform from the test driver instead.
        ++ [ { nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux"; } ];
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
in
{
  inherit
    mkVexosSystem
    vexosModules
    fixtureSystems
    isolationChecks
    schema
    ;
}
