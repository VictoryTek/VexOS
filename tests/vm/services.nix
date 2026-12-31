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
      specialisation.cockpit.configuration.vexos.services.cockpit.enable = true;
    };

    # Another machine on the LAN.
    nodes.client =
      { pkgs, ... }:
      {
        boot.supportedFilesystems = [ "nfs" ];
        environment.systemPackages = [ pkgs.samba ];
      };

    testScript = ''
      import json

      on = "/run/booted-system/specialisation/dockhand/bin/switch-to-configuration test"
      off = "/run/booted-system/bin/switch-to-configuration test"
      # The state file names the machine, so the node name resolves nowhere.
      address = "${nodes.server.networking.primaryIPAddress}"
      health = f"curl -sf --max-time 10 http://{address}:8073/api/health"

      def listeners():
          return set(server.succeed("ss -ltnH | awk '{print $4}'").splitlines())

      def api(path, body=None):
          post = f" -H 'content-type: application/json' -d '{json.dumps(body)}'" if body else ""
          return json.loads(server.succeed(f"curl -sf --max-time 30{post} http://localhost:8073/api/{path}"))

      def check_port_closed(port=8073):
          # Something answers on the port, so only the firewall keeps the client out.
          server.succeed(f"systemd-run --collect --unit=probe ${pkgs.python3}/bin/python3 -m http.server {port} -d /var/empty")
          server.wait_until_succeeds(f"curl -sf --max-time 5 http://localhost:{port}/", timeout=60)
          # SSH answers, so the address is right.
          client.succeed(f"timeout 10 bash -c '</dev/tcp/{address}/22'")
          client.fail(f"curl -sf --max-time 5 http://{address}:{port}/")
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
          assert new == {"0.0.0.0:8073"}, new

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

      cockpit_on = "/run/booted-system/specialisation/cockpit/bin/switch-to-configuration test"
      web = f"https://{address}:9090"

      def reachable(ports):
          return {p for p in ports if client.execute(f"timeout 5 bash -c '</dev/tcp/{address}/{p}'")[0] == 0}

      def public_ports(lines):
          return {int(line.rsplit(":", 1)[1]) for line in lines if not line.startswith(("127.", "[::1]"))}

      def smb(command):
          return f"smbclient //{address}/media -U vex%hunter2 -c '{command}'"

      with subtest("Cockpit is off by default"):
          server.succeed(off)
          server.fail("systemctl cat cockpit.socket samba-smbd.service nfs-server.service")
          for port in (9090, 445, 2049):
              check_port_closed(port)

      with subtest("enabled: only the web interface, SMB and NFS answer on the LAN"):
          before = listeners()
          server.succeed(cockpit_on)
          server.wait_for_unit("cockpit.socket")
          server.wait_for_unit("samba-smbd.service")
          server.wait_for_unit("nfs-server.service")
          new = public_ports(listeners() - before)
          assert {9090, 445, 2049} <= new, new
          assert reachable(new) == {9090, 445, 2049}, reachable(new)

      with subtest("the primary user logs in from another machine and gets a session"):
          server.succeed("echo vex:hunter2 | chpasswd")
          client.wait_until_succeeds(f"curl -skf --max-time 30 -c jar -u vex:hunter2 {web}/cockpit/login", timeout=120)
          # The browser's session runs over a websocket, which checks its origin.
          upgrade = (
              "curl -sk --http1.1 --max-time 10 -b jar -i -N -o answer"
              " -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13'"
              " -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' -H 'Sec-WebSocket-Protocol: cockpit1'"
          )
          client.execute(f"{upgrade} -H 'Origin: {web}' {web}/cockpit/socket")
          client.succeed("head -1 answer | grep -q ' 101 '")
          client.execute(f"{upgrade} -H 'Origin: https://elsewhere:9090' {web}/cockpit/socket")
          client.succeed("head -1 answer | grep -q ' 403 '")

      with subtest("the plugins are served and find the programs they run"):
          for page, title in (("navigator", "Navigator"), ("file-sharing", "File Sharing"), ("identities", "Users and Groups")):
              client.succeed(f"curl -skf --max-time 30 -b jar {web}/cockpit/@localhost/{page}/index.html | grep '<title>.*{title}'")
          # The PATH a Cockpit session starts with.
          path = "/etc/cockpit/bin:/run/wrappers/bin:/run/current-system/sw/bin"
          for program in "python3 net smbpasswd pdbedit smbcontrol exportfs setfacl getfattr file zip inotifywait rsync useradd chpasswd chage ssh-keygen".split():
              server.succeed(f"env -i PATH={path} bash -c 'command -v {program}'")
          # The units File Sharing shows.
          server.succeed("systemctl is-active smbd.service nfs-server.service")

          # Navigator runs its scripts by path, which has to exist here.
          navigator = "/etc/cockpit/share/cockpit/navigator"
          server.fail(f"grep -rq /usr/share/cockpit {navigator}/")
          server.fail(f"grep -rqF \"'/bin/bash'\" {navigator}/components")
          server.succeed(f"env PATH={path} $(grep -ohE '/nix/store/[^\"]*/fail-if-exists.py3' {navigator}/functions.js) /nonexistent")
          # Downloading a folder packs it first.
          server.succeed("mkdir -p /tmp/folder/sub && echo x > /tmp/folder/sub/file")
          server.succeed(f"env PATH={path} $(grep -ohE '/nix/store/[^\"]*/zip-for-download.py3' {navigator}/components/NavContextMenu.js) /tmp /tmp/folder | grep archive-path")

      with subtest("a share added as File Sharing adds it is served over SMB"):
          server.succeed("install -d -o vex /srv/media && echo from-server > /srv/media/hello")
          server.succeed("printf 'hunter2\\nhunter2\\n' | smbpasswd -s -a vex")
          server.succeed("net conf addshare media /srv/media writeable=y guest_ok=n")
          client.wait_until_succeeds(smb("get hello -") + " | grep from-server", timeout=60)
          client.fail(f"smbclient //{address}/media -N -c ls")

      with subtest("an export written where File Sharing writes it is served over NFS"):
          server.succeed("echo '\"/srv/media\" *(ro,fsid=1)' > /etc/exports.d/cockpit-file-sharing.exports && exportfs -ra")
          client.succeed(f"mkdir -p /mnt && mount -t nfs4 {address}:/srv/media /mnt && grep -q from-server /mnt/hello && umount /mnt")

      with subtest("disabled: no listener, closed ports, shares kept"):
          server.succeed(off)
          server.fail("systemctl cat cockpit.socket samba-smbd.service nfs-server.service")
          server.fail("ss -ltnH | grep -qE ':(9090|445|2049) '")
          for port in (9090, 445, 2049):
              check_port_closed(port)
          server.succeed("test -s /etc/exports.d/cockpit-file-sharing.exports")
          server.succeed("test -s /var/lib/samba/registry.tdb")

      with subtest("enabled again: the shares are still there"):
          server.succeed(cockpit_on)
          server.wait_for_unit("samba-smbd.service")
          client.wait_until_succeeds(smb("get hello -") + " | grep from-server", timeout=60)
    '';
  }
)
