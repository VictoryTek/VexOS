# The service catalog on a QEMU server: each service off by default, running
# once enabled, and gone again with its data kept once disabled
# (docs/adr/0017-service-catalog.md).
{ pkgs, vexos }:
let
  image = import ./container-image.nix { inherit pkgs; };
in
pkgs.testers.runNixOSTest (
  { nodes, ... }:
  {
    name = "vexos-services";

    nodeDefaults = ./role-defaults.nix;

    nodes.server = {
      imports = vexos.vexosModules {
        hardware = ../stub-hardware.nix;
        state = builtins.fromJSON (builtins.readFile ../fixtures/server-headless/vexos.json);
      };
      virtualisation = {
        memorySize = 4096;
        cores = 2;
        diskSize = 8192;
      };
      system.switch.enable = true;
      specialisation.dockhand.configuration.vexos.services.dockhand.enable = true;
    };

    # Another machine on the LAN.
    nodes.client = { };

    testScript = ''
      import json

      on = "/run/booted-system/specialisation/dockhand/bin/switch-to-configuration test"
      off = "/run/booted-system/bin/switch-to-configuration test"
      # The state file names the machine, so the node name resolves nowhere.
      address = "${nodes.server.networking.primaryIPAddress}"
      health = f"curl -sf --max-time 10 http://{address}:8073/api/health"

      def listeners():
          return set(server.succeed("ss -ltnuH | awk '{print $1, $5}'").splitlines())

      def api(path, body=None):
          post = f" -H 'content-type: application/json' -d '{json.dumps(body)}'" if body else ""
          return json.loads(server.succeed(f"curl -sf --max-time 30{post} http://localhost:8073/api/{path}"))

      def check_port_closed():
          # Something answers on the port, so only the firewall keeps the client out.
          server.succeed("systemd-run --unit=probe ${pkgs.python3}/bin/python3 -m http.server 8073 -d /var/empty")
          server.wait_until_succeeds("curl -sf --max-time 5 http://localhost:8073/")
          # SSH answers, so the address is right.
          client.succeed(f"timeout 10 bash -c '</dev/tcp/{address}/22'")
          client.fail(f"curl -sf --max-time 5 http://{address}:8073/")
          server.succeed("systemctl stop probe")

      start_all()
      server.wait_for_unit("multi-user.target")
      client.wait_for_unit("multi-user.target")

      with subtest("Dockhand is off by default"):
          server.fail("systemctl cat podman-dockhand.service")
          server.fail("test -e /var/lib/dockhand")
          check_port_closed()

      with subtest("enabled: the web interface answers on the LAN and opens nothing else"):
          before = listeners()
          server.succeed(on)
          server.wait_for_unit("podman-dockhand.service")
          client.wait_until_succeeds(health, timeout=300)
          new = {line for line in listeners() - before if "127.0.0.1" not in line and "[::1]" not in line}
          assert new == {"tcp 0.0.0.0:8073"}, new

      with subtest("Dockhand sees the containers of Podman"):
          server.succeed("docker load -i ${image}")
          server.succeed("docker run -d --name web vexos-test httpd -f -h /www")
          env = api("environments", {"name": "local", "connectionType": "socket", "socketPath": "/var/run/docker.sock"})
          names = [c["name"] for c in api(f"containers?env={env['id']}")]
          assert "web" in names, names

      with subtest("disabled: no listener, closed port, data kept"):
          server.succeed(off)
          server.fail("systemctl cat podman-dockhand.service")
          server.fail("ss -ltnH | grep -q ':8073 '")
          server.fail("docker container exists dockhand")
          server.succeed("test -d /var/lib/dockhand/db")
          check_port_closed()

      with subtest("enabled again: the settings are still there"):
          server.succeed(on)
          client.wait_until_succeeds(health, timeout=300)
          assert [e["name"] for e in api("environments")] == ["local"]
    '';
  }
)
