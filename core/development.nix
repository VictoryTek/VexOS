# The development feature (docs/adr/0034-development.md): toolchains and
# command-line agents on every machine, and with a display the editor and the
# desktop clients. Containers are Podman's (core/containers.nix), on every role.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.vexos.development;
  craftClis = pkgs.callPackage ../pkgs/craft-clis { };
  inherit ((import ../pkgs/craft-apps { inherit (pkgs) lib fetchurl; })) craft-anything;

  # The path that stays valid after an update and a garbage collection.
  ghCredential = [
    ""
    "!/run/current-system/sw/bin/gh auth git-credential"
  ];
in
{
  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        # These and no other unfree packages.
        nixpkgs.config.allowUnfreePackages = [
          "claude-code"
          "chatgpt-desktop"
        ];

        environment.systemPackages = with pkgs; [
          # Python
          python3
          uv
          ruff
          # JavaScript and TypeScript
          nodejs
          bun
          pnpm
          typescript
          # Go, and Rust through rustup: toolchains live in ~/.rustup.
          go
          rustup
          # The C compiler and linker native modules and Rust builds call.
          gcc

          # `docker compose`, on Podman.
          docker-compose

          # Command-line tools
          gh
          jq
          yq-go
          sqlite
          httpie
          mkcert
          pre-commit

          # Nix
          nil
          mcp-nixos
          nixpkgs-fmt
          nix-output-monitor

          # Agents
          claude-code
          codex
          opencode
          craftClis.photocraft-cli
          craftClis.solidcraft-cli
        ];

        programs.git.lfs.enable = true;

        # An empty helper first drops the helpers set before this one.
        programs.git.config.credential = {
          "https://github.com".helper = ghCredential;
          "https://gist.github.com".helper = ghCredential;
        };
      }

      (lib.mkIf config.vexos.display {
        environment.systemPackages = [
          pkgs.vscodium-fhs
          (pkgs.callPackage ../pkgs/t3code { })
          (pkgs.callPackage ../pkgs/chatgpt-desktop { })
          pkgs.opencode-desktop
        ];
      })

      (lib.mkIf (config.vexos.display && config.vexos.flatpak.enable) {
        environment.systemPackages = [ pkgs.flatpak-builder ];

        services.flatpak.packages = [
          # Not in nixpkgs: the maintained GitHub Desktop fork.
          "io.github.pol_rivero.github-desktop-plus"
          {
            inherit (craft-anything) appId;
            sha256 = craft-anything.hash;
            bundle = "${craft-anything.bundle}";
          }
        ];
      })
    ]
  );
}
