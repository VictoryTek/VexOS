# The development feature on a headless server: the toolchain as the primary
# user, and `docker` on Podman with Compose, without the server role's
# services (docs/adr/0034-development.md).
{ pkgs, vexos }:
let
  image = import ./container-image.nix { inherit pkgs; };
  compose = pkgs.writeText "compose.yaml" ''
    services:
      web:
        image: localhost/vexos-test:latest
        command: httpd -f -p 80 -h /www
        ports:
          - "127.0.0.1:8099:80"
  '';
in
pkgs.testers.runNixOSTest {
  name = "vexos-development";

  # Unfree packages, so the system sets nixpkgs.config.
  node.pkgsReadOnly = false;

  nodeDefaults = ./role-defaults.nix;
  nodes.machine = {
    imports = vexos.vexosModules {
      hardware = ../stub-hardware.nix;
      state = (builtins.fromJSON (builtins.readFile ../fixtures/server-headless/vexos.json)) // {
        development.enable = true;
      };
    };
    virtualisation = {
      memorySize = 4096;
      cores = 2;
      diskSize = 4096;
    };
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")

    def user(command):
        return machine.succeed(f"su - vex -c '{command}'")

    with subtest("the toolchain starts for the primary user"):
        for command in [
            "python3 --version", "uv --version", "ruff --version", "node --version",
            "bun --version", "pnpm --version", "tsc --version", "go version",
            "rustup --version", "gcc --version", "make --version", "gh --version", "git lfs version",
            "nil --version", "timeout 60 mcp-nixos < /dev/null", "claude --version", "codex --version",
            "opencode --version", "photocraft-cli --version", "solidcraft-cli --version",
            "jq --version", "yq --version", "sqlite3 --version", "http --version",
            "mkcert -version", "pre-commit --version", "nom --version",
            "echo {} | nixpkgs-fmt",
        ]:
            user(command)

    with subtest("git asks gh for GitHub credentials, and holds no identity"):
        helper = user("git config --get-all credential.https://github.com.helper")
        assert "gh auth git-credential" in helper, helper
        machine.fail("su - vex -c 'git config user.name'")
        machine.fail("su - vex -c 'git config user.email'")

    with subtest("no graphical tool on a headless machine"):
        for tool in ["codium", "t3code", "chatgpt", "opencode-desktop", "flatpak"]:
            machine.fail(f"command -v {tool}")

    with subtest("docker runs on Podman, as the primary user, with Compose"):
        # Lingering gives the user the runtime directory and the API socket a
        # login session has.
        machine.succeed("loginctl enable-linger vex")
        uid = machine.succeed("id -u vex").strip()
        machine.wait_for_unit(f"user@{uid}.service")
        env = f"XDG_RUNTIME_DIR=/run/user/{uid}"
        user(f"{env} systemctl --user start podman.socket")
        user(f"{env} docker load < ${image}")
        user(f"{env} docker run --rm localhost/vexos-test:latest true")
        user("mkdir app && cp ${compose} app/compose.yaml")
        user(f"cd app && {env} docker compose up -d")
        machine.wait_until_succeeds("curl -sf http://127.0.0.1:8099/ | grep vexos-container", timeout=60)
        user(f"cd app && {env} docker compose down")
        machine.fail("id -nG vex | grep -qw podman")

    with subtest("vex lists the development recipes"):
        recipes = machine.succeed("vex --list")
        assert "development-enable" in recipes and "development-disable" in recipes, recipes
  '';
}
