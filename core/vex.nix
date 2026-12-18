# The `vex` command and the recipes behind it (docs/adr/0016-vex-recipes.md).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.vex;
  vexctl = (pkgs.callPackage ../vexctl/package.nix { }).package;

  # Core recipes first, then each module's fragment, in the order modules add them.
  justfile = pkgs.concatText "vex.just" ([ ./vex/justfile ] ++ cfg.fragments);

  vex = pkgs.writeShellApplication {
    name = "vex";
    runtimeInputs = [
      pkgs.just
      vexctl
    ];
    text = ''
      exec just --justfile ${justfile} --working-directory /etc/nixos "$@"
    '';
  };
in
{
  options.programs.vex.fragments = lib.mkOption {
    type = lib.types.listOf lib.types.path;
    default = [ ];
    description = "Justfile fragments of the modules on this machine, appended after the core recipes. Each is one-command recipes (ADR 0016).";
  };

  config.environment.systemPackages = [
    vex
    vexctl
    pkgs.nh
    pkgs.nvd
    pkgs.openssh
    pkgs.ssh-to-age
  ];
}
