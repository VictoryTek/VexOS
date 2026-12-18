{
  description = "VexOS: a hardware-agnostic NixOS distribution";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  inputs.sops-nix = {
    url = "github:Mic92/sops-nix";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    {
      self,
      nixpkgs,
      sops-nix,
    }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      vexos = import ./lib { inherit nixpkgs sops-nix; };
      vexctl = pkgs.callPackage ./vexctl/package.nix { };
    in
    {
      lib = {
        inherit (vexos) mkVexosSystem vexosModules schema;
      };

      # One system per test fixture. CI evaluates these; real machines build
      # through template/flake.nix instead.
      nixosConfigurations = vexos.fixtureSystems ./tests/fixtures;

      # `nix build` and `nix run` build vexctl; every system also installs it (core/vex.nix).
      packages.${system} = {
        vexctl = vexctl.package;
        default = vexctl.package;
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

      checks.${system} = vexos.isolationChecks // {
        vexctl = vexctl.package;
        vexctl-lint = vexctl.lint;
        vm-desktop = import ./tests/vm/desktop.nix { inherit pkgs vexos; };
        vm-secrets = import ./tests/vm/secrets.nix { inherit pkgs vexos; };
      };

      formatter.${system} = pkgs.nixfmt;
    };
}
