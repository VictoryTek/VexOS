{
  description = "VexOS: a hardware-agnostic NixOS distribution";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  inputs.sops-nix = {
    url = "github:Mic92/sops-nix";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  inputs.gliff = {
    url = "github:VictoryTek/gliff";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  inputs.nix-flatpak.url = "github:gmodena/nix-flatpak";

  inputs.vex-vpn = {
    url = "github:VictoryTek/vex-vpn";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  inputs.vextheater = {
    url = "github:VictoryTek/VexTheater";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    {
      self,
      nixpkgs,
      sops-nix,
      gliff,
      nix-flatpak,
      vextheater,
      vex-vpn,
    }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      vexos = import ./lib {
        inherit
          nixpkgs
          sops-nix
          gliff
          nix-flatpak
          vextheater
          vex-vpn
          ;
      };
      vexctl = pkgs.callPackage ./vexctl/package.nix { };

      # The installer: `vexctl install` with the tools it runs and this
      # release's disk layouts and wrapper flake (docs/adr/0018-installer.md).
      # A layout may import from core/, so the whole source ships with it.
      installerTools = with pkgs; [
        disko
        mkpasswd
        nixos-install-tools
        util-linux
        btrfs-progs
        dosfstools
        systemd
        git
        nix
      ];
      installer = pkgs.writeShellApplication {
        name = "vexos-install";
        runtimeInputs = [ vexctl.package ] ++ installerTools;
        text = ''
          # disko evaluates its layout against <nixpkgs>, which a flake-only
          # system does not define.
          export NIX_PATH="nixpkgs=${pkgs.path}''${NIX_PATH:+:$NIX_PATH}"
          exec vexctl install \
            --profiles-dir ${self}/profiles \
            --template ${./template/flake.nix} \
            --state-version ${pkgs.lib.trivial.release} \
            "$@"
        '';
      };
    in
    {
      lib = {
        inherit (vexos)
          mkVexosSystem
          vexosModules
          reservedUserNames
          schema
          optionDocs
          ;
      };

      # One system per test fixture. CI evaluates these; real machines build
      # through template/flake.nix instead.
      nixosConfigurations = vexos.fixtureSystems ./tests/fixtures;

      # `nix build` and `nix run` build vexctl; every system also installs it (core/vex.nix).
      packages.${system} = {
        vexctl = vexctl.package;
        default = vexctl.package;
        inherit installer;
      };

      devShells.${system}.default = pkgs.mkShell {
        packages = with pkgs; [
          cargo
          rustc
          clippy
          rustfmt
          rust-analyzer
        ];
      };

      checks.${system} =
        vexos.isolationChecks
        // vexos.gpuDisplayChecks
        // vexos.serviceDisplayChecks
        // vexos.jellyfinGpuChecks
        // vexos.gliffUnlockChecks
        // vexos.gamingChecks
        // vexos.developmentChecks
        // vexos.virtualizationChecks
        // vexos.print3dChecks
        // vexos.vpnChecks
        // vexos.shareGidChecks
        // vexos.secretPathChecks
        // vexos.serviceMountChecks
        // vexos.invalidStateChecks
        // {
          vexctl = vexctl.test;
          vexctl-lint = vexctl.lint;
          brave-origin = pkgs.callPackage ./pkgs/brave-origin { };
          # A bundle holds its app ID as `app/<id>/x86_64/stable` near its start;
          # an upstream rename would silently orphan the app-grid entries.
          craft-apps =
            let
              craft = import ./pkgs/craft-apps { inherit (pkgs) lib fetchurl; };
              verify = app: ''
                head -c 262144 ${app.bundle} | grep -aF "app/${app.appId}/x86_64/stable" >/dev/null \
                  || { echo "${app.appId}: bundle does not declare this app ID" >&2; exit 1; }
              '';
            in
            pkgs.runCommand "craft-apps" { } (
              pkgs.lib.concatMapStrings verify (builtins.attrValues craft) + "touch $out"
            );
          t3code = pkgs.callPackage ./pkgs/t3code { };
          chatgpt-desktop =
            (import nixpkgs {
              inherit system;
              config.allowUnfreePredicate = p: nixpkgs.lib.getName p == "chatgpt-desktop";
            }).callPackage
              ./pkgs/chatgpt-desktop
              { };
          craft-clis =
            let
              clis = pkgs.callPackage ./pkgs/craft-clis { };
            in
            pkgs.runCommand "craft-clis" { } ''
              ${clis.photocraft-cli}/bin/photocraft-cli --version
              ${clis.solidcraft-cli}/bin/solidcraft-cli --version
              touch $out
            '';
          vm-desktop = import ./tests/vm/desktop.nix { inherit pkgs vexos; };
          vm-gaming = import ./tests/vm/gaming.nix { inherit pkgs vexos; };
          vm-development = import ./tests/vm/development.nix { inherit pkgs vexos; };
          vm-virtualization = import ./tests/vm/virtualization.nix { inherit pkgs vexos; };
          vm-htpc = import ./tests/vm/htpc.nix { inherit pkgs vexos; };
          vm-vpn = import ./tests/vm/vpn.nix { inherit pkgs vexos; };
          vm-server = import ./tests/vm/server.nix { inherit pkgs vexos; };
          vm-services = import ./tests/vm/services.nix { inherit pkgs vexos; };
          vm-secrets = import ./tests/vm/secrets.nix { inherit pkgs vexos; };
          vm-recovery = import ./tests/vm/recovery.nix { inherit pkgs vexos; };
          vm-zfs = import ./tests/vm/zfs.nix { inherit pkgs vexos; };
          vm-mergerfs = import ./tests/vm/mergerfs.nix { inherit pkgs vexos; };
          vm-nas-sync = import ./tests/vm/nas-sync.nix { inherit pkgs vexos; };
          vm-upgrade =
            let
              previous = import ./tests/vm/previous-release.nix {
                inherit
                  nixpkgs
                  sops-nix
                  gliff
                  nix-flatpak
                  vextheater
                  vex-vpn
                  ;
              };
            in
            pkgs.linkFarm "vexos-upgrade-tests" {
              bootstrap = import ./tests/vm/upgrade.nix { inherit pkgs vexos previous; };
              updater = import ./tests/vm/update.nix {
                inherit
                  pkgs
                  vexos
                  previous
                  self
                  sops-nix
                  gliff
                  nix-flatpak
                  vextheater
                  vex-vpn
                  ;
              };
            };
          vm-installer = pkgs.linkFarm "vexos-installer-tests" (
            pkgs.lib.genAttrs [ "server" "desktop" "htpc" ] (
              role:
              import ./tests/vm/installer.nix {
                inherit
                  pkgs
                  vexos
                  self
                  sops-nix
                  gliff
                  nix-flatpak
                  vextheater
                  vex-vpn
                  installer
                  role
                  ;
              }
            )
          );
        };

      formatter.${system} = pkgs.nixfmt;
    };
}
