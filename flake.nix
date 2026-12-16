{
  description = "VexOS: a hardware-agnostic NixOS distribution";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      vexos = import ./lib { inherit nixpkgs; };
    in
    {
      lib = {
        inherit (vexos) mkVexosSystem vexosModules schema;
      };

      # One system per test fixture. CI evaluates these; real machines build
      # through template/flake.nix instead.
      nixosConfigurations = vexos.fixtureSystems ./tests/fixtures;

      checks.${system} = vexos.isolationChecks // {
        vm-desktop = import ./tests/vm/desktop.nix { inherit pkgs vexos; };
      };

      formatter.${system} = pkgs.nixfmt;
    };
}
