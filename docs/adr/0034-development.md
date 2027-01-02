# 0034. Development as one setting

Status: accepted

## Context

vexos-nix had a development feature toggle with toolchains, an editor, coding agents and Docker 29 (`docs/parity.md` §7). It took several packages from `nixpkgs-unstable` and set up git through home-manager, and neither input exists here. VexOS runs Podman on every role ([ADR 0001](0001-podman-only-container-runtime.md)). This adds no role, flake input or service category.

## Decision

- `vexos.development.enable`, off by default, on any role, with or without a display. `vex development-enable` and `vex development-disable` set it.
- Every machine with it gets Python with uv and ruff, Node, Bun, pnpm, TypeScript, Go, rustup, gcc, make, gh, jq, yq, sqlite, httpie, mkcert, pre-commit, git-lfs, nil, nixpkgs-fmt, nix-output-monitor, mcp-nixos, Docker Compose, and the Claude Code, Codex, opencode, PhotoCraft and SolidCraft command-line tools.
- A machine with a display also gets VSCodium, T3 Code, ChatGPT desktop and opencode desktop, and from Flatpak, while `flatpak.enable` is on, GitHub Desktop Plus, Craft Anything and flatpak-builder.
- Docker is Podman's `docker` command. The user stays out of the `podman` group.
- git asks `gh` for GitHub credentials, through the system git configuration. No name, email address or account is set ([ADR 0007](0007-no-personal-data-and-sops-secrets.md)).
- Packages come from the pinned nixpkgs release, with no `nixpkgs-unstable` input. Where that is not enough the package is pinned here: T3 Code (`pkgs/t3code`, nixpkgs is releases behind), ChatGPT desktop (`pkgs/chatgpt-desktop`, not in nixpkgs) and the Craft command-line tools (`pkgs/craft-clis`, at the versions of the app bundles).
- Weekly workflows bump T3 Code and ChatGPT desktop, and the daily Craft one the command-line tools, through pull requests that merge once CI passes, as Brave Origin's does ([ADR 0026](0026-desktop-packages-and-browsers.md)).
- It allows the unfree packages it names, Claude Code and ChatGPT desktop.
- Not carried over: the `gh co` alias, and the `rust-repair` recipe ([ADR 0016](0016-vex-recipes.md)).

## Consequences

- A development system is several gigabytes larger.
- Claude Code, Codex and opencode are as old as the nixpkgs release's, which lags their upstreams.
- The vendor binaries merge with no human review once CI passes, which checks that they build, not what they do.
- rustup patches each toolchain to a store path of this system. After an update and a garbage collection `cargo` can fail with "No such file or directory": uninstall that toolchain and install it again.
- Turning the setting off, with `flatpak.enable` still on, uninstalls the two Flatpak apps.

## Enforced by

The `development-*` checks evaluate it with and without a display and without Flatpak, and check that a system with it off has none of it. `vm-development` runs the toolchain, `docker` and `docker compose` on a headless server. The `desktop-development` fixture is a desktop with it, and the `t3code`, `chatgpt-desktop` and `craft-clis` checks build the pinned packages. No test opens a graphical application.
