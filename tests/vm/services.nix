# The service catalog on a QEMU server: each service off by default, running
# once enabled, and gone again with its data kept once disabled
# (docs/adr/0017-service-catalog.md).
{ pkgs, vexos }:
let
  inherit (pkgs) lib;
  image = import ./container-image.nix { inherit pkgs; };
in
pkgs.testers.runNixOSTest (
  { nodes, ... }:
  let
    fixture = builtins.fromJSON (builtins.readFile ../fixtures/server-headless/vexos.json);
    # A NAS share with media that only its group may read, for Jellyfin.
    nas = {
      storage.remote = [
        {
          type = "nfs";
          server = nodes.client.networking.primaryIPAddress;
          export = "/srv/nas";
          mountPoint = "/mnt/media";
          gid = 3000;
        }
      ];
    };
    share =
      (vexos.mkVexosSystem {
        hardware = ../stub-hardware.nix;
        state = fixture // nas;
      }).config.fileSystems."/mnt/media";
    jellyfin = {
      vexos = nas // {
        services.jellyfin.enable = true;
      };
      # The test VM replaces `fileSystems`, so it takes the share's entry from
      # the state file's system.
      virtualisation.fileSystems."/mnt/media" = {
        inherit (share) device fsType options;
      };
    };
  in
  {
    name = "vexos-services";

    nodeDefaults = ./role-defaults.nix;

    nodes.server = {
      imports = vexos.vexosModules {
        hardware = ../stub-hardware.nix;
        state = fixture;
      };
      virtualisation = {
        memorySize = 4096;
        cores = 2;
        diskSize = 8192;
      };
      system.switch.enable = true;
      specialisation.dockhand.configuration.vexos.services.dockhand.enable = true;
      specialisation.cockpit.configuration.vexos.services.cockpit.enable = true;
      specialisation.proxy.configuration.vexos.services.nginx-proxy-manager.enable = true;
      specialisation.kuma.configuration.vexos.services.uptime-kuma.enable = true;
      specialisation.jellyfin.configuration = jellyfin;
      specialisation.jellyfin-mounts.configuration = lib.recursiveUpdate jellyfin {
        vexos.services.jellyfin.mediaMounts = [ "/mnt/media" ];
      };
      # The VM has no internet: a name of its own stands in for recursion.
      specialisation.unbound.configuration = {
        vexos.services.unbound.enable = true;
        services.unbound.settings.server.local-data = [ ''"app.example. A 10.1.2.3"'' ];
      };
      specialisation.adguard.configuration.vexos.services.adguard.enable = true;
      specialisation.adguard-unbound.configuration = {
        vexos.services.adguard.enable = true;
        vexos.services.unbound.enable = true;
        services.unbound.settings.server.local-data = [
          ''"app.example. A 10.1.2.3"''
          ''"ads.example. A 10.1.2.4"''
        ];
      };
      # The VM has no internet: the block list is a file, with no default to fetch.
      specialisation.pihole.configuration = {
        vexos.services.pihole.enable = true;
        vexos.services.unbound.enable = true;
        services.unbound.settings.server.local-data = [
          ''"app.example. A 10.1.2.3"''
          ''"ads.example. A 10.1.2.4"''
        ];
        environment.etc."pihole-test-list".text = "0.0.0.0 ads.example\n";
        services.pihole-ftl.lists = [ { url = "file:///etc/pihole-test-list"; } ];
        # Pi-hole reads its lists only once these resolve.
        networking.hosts."127.0.0.1" = [
          "raw.githubusercontent.com"
          "github.com"
          "ftl.pi-hole.net"
        ];
      };
      specialisation.ntfy.configuration.vexos.services.ntfy.enable = true;
      specialisation.scrutiny.configuration.vexos.services.scrutiny.enable = true;
      # A data disk that is not there.
      specialisation.kuma-no-disk.configuration = {
        vexos.services.uptime-kuma.enable = true;
        virtualisation.fileSystems."/var/lib/private/uptime-kuma" = {
          device = "/dev/disk/by-label/absent";
          fsType = "ext4";
          options = [
            "nofail"
            "x-systemd.device-timeout=5"
          ];
        };
      };
    };

    # Another machine on the LAN.
    nodes.client =
      { pkgs, ... }:
      {
        boot.supportedFilesystems = [ "nfs" ];
        # The NAS of Jellyfin's share.
        services.nfs.server.enable = true;
        networking.firewall.allowedTCPPorts = [ 2049 ];
        environment.systemPackages = [
          pkgs.dig
          pkgs.samba
          (import ./kuma-client.nix pkgs)
        ];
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
          server.fail("pgrep -x nfsdcld")

      with subtest("enabled again: the shares are still there"):
          server.succeed(cockpit_on)
          server.wait_for_unit("samba-smbd.service")
          client.wait_until_succeeds(smb("get hello -") + " | grep from-server", timeout=60)
          server.wait_until_succeeds("pgrep -x nfsdcld", timeout=60)

      with subtest("a restart of the NFS server brings nfsdcld back"):
          server.succeed("timeout 60 systemctl restart nfs-server.service")
          server.wait_until_succeeds("pgrep -x nfsdcld", timeout=60)

      proxy_on = "/run/booted-system/specialisation/proxy/bin/switch-to-configuration test"
      admin = f"http://{address}:81/api"
      proxied = f"curl -sf --max-time 10 -H 'Host: app.lan' http://{address}/ | grep from-loopback"

      def post(path, body, token=None):
          auth = f" -H 'authorization: Bearer {token}'" if token else ""
          return json.loads(client.succeed(
              f"curl -sf --max-time 30{auth} -H 'content-type: application/json' -d '{json.dumps(body)}' {admin}/{path}"
          ))

      def status():
          return json.loads(client.succeed(f"curl -sf --max-time 10 {admin}/"))

      with subtest("Nginx Proxy Manager is off by default"):
          server.succeed(off)
          server.fail("systemctl cat podman-nginx-proxy-manager.service")
          server.fail("test -e /var/lib/nginx-proxy-manager")
          for port in (80, 81, 443):
              check_port_closed(port)

      with subtest("enabled: only HTTP, HTTPS and the web interface answer on the LAN"):
          before = listeners()
          server.succeed(proxy_on)
          server.wait_for_unit("podman-nginx-proxy-manager.service")
          client.wait_until_succeeds(f"curl -sf --max-time 10 {admin}/", timeout=600)
          new = public_ports(listeners() - before)
          # 3000 is the backend behind the web interface; the firewall keeps it in.
          assert new == {80, 81, 443, 3000}, new
          assert reachable(new) == {80, 81, 443}, reachable(new)

      with subtest("no login is preset: the first visitor creates the administrator"):
          assert not status()["setup"], status()
          post("users", {
              "name": "Admin", "nickname": "Admin", "email": "admin@example.org",
              "auth": {"type": "password", "secret": "correct-horse-battery"},
          })
          assert status()["setup"], status()

      with subtest("a proxy host forwards to a service on the server's loopback"):
          server.succeed("mkdir -p /tmp/app && echo from-loopback > /tmp/app/index.html")
          server.succeed("systemd-run --collect --unit=app ${pkgs.python3}/bin/python3 -m http.server 8999 --bind 127.0.0.1 -d /tmp/app")
          token = post("tokens", {"identity": "admin@example.org", "secret": "correct-horse-battery"})["token"]
          post("nginx/proxy-hosts", {
              "domain_names": ["app.lan"], "forward_scheme": "http",
              "forward_host": "127.0.0.1", "forward_port": 8999,
          }, token)
          client.wait_until_succeeds(proxied, timeout=60)

      with subtest("disabled: no listener, closed ports, data kept"):
          server.succeed(off)
          server.fail("systemctl cat podman-nginx-proxy-manager.service")
          server.fail("ss -ltnH | grep -qE ':(80|81|443|3000) '")
          server.fail("docker container exists nginx-proxy-manager")
          server.succeed("test -s /var/lib/nginx-proxy-manager/data/database.sqlite")
          for port in (80, 81, 443):
              check_port_closed(port)

      with subtest("enabled again: the administrator and the proxy host are still there"):
          server.succeed(proxy_on)
          client.wait_until_succeeds(proxied, timeout=300)
          # nginx forwards before the backend of the web interface is up.
          client.wait_until_succeeds(f"curl -sf --max-time 10 {admin}/", timeout=300)
          assert status()["setup"], status()

      kuma_on = "/run/booted-system/specialisation/kuma/bin/switch-to-configuration test"

      def kuma(command):
          return client.succeed(f"timeout 120 kuma http://{address}:3001 {command}")

      with subtest("Uptime Kuma is off by default"):
          server.succeed(off)
          server.fail("systemctl cat uptime-kuma.service")
          server.fail("test -e /var/lib/uptime-kuma")
          check_port_closed(3001)

      with subtest("enabled: the web interface answers on the LAN and opens nothing else"):
          before = listeners()
          server.succeed(kuma_on)
          server.wait_for_unit("uptime-kuma.service")
          # A first start answers on the port while it migrates its database, too,
          # and closes it before the server itself opens it.
          server.wait_until_succeeds("journalctl -u uptime-kuma | grep 'SERVER.*Listening on'", timeout=300)
          client.wait_until_succeeds(f"curl -sf --max-time 10 http://{address}:3001/", timeout=300)
          new = public_ports(listeners() - before)
          assert new == {3001}, new

      with subtest("no login is preset, and HTTP and ping monitors report up"):
          kuma("setup")

      with subtest("disabled: no listener, closed port, data kept"):
          server.succeed(off)
          server.fail("systemctl cat uptime-kuma.service")
          server.fail("ss -ltnH | grep -q ':3001 '")
          server.succeed("test -s /var/lib/uptime-kuma/kuma.db")
          check_port_closed(3001)

      with subtest("the data disk is not there: Uptime Kuma does not start"):
          # The switch reports the mount that failed.
          server.execute("/run/booted-system/specialisation/kuma-no-disk/bin/switch-to-configuration test")
          server.succeed("systemctl cat uptime-kuma.service")
          server.fail("systemctl is-active uptime-kuma.service")
          server.fail("ss -ltnH | grep -q ':3001 '")
          server.succeed(off)

      with subtest("enabled again: the login and the monitors are still there"):
          server.succeed(kuma_on)
          client.wait_until_succeeds(f"curl -sf --max-time 10 http://{address}:3001/", timeout=300)
          kuma("check")

      with subtest("a Docker volume copied as docs/docker-migration.md says is taken over"):
          server.succeed(off)
          # As the container left it: files of root.
          volume = "/var/lib/docker/volumes/uptime-kuma-data/_data"
          server.succeed(f"mkdir -p {volume} && cp -r /var/lib/uptime-kuma/. {volume} && chown -R root:root {volume}")
          # Only the volume has the data now.
          server.succeed("rm -r /var/lib/private/uptime-kuma && rm /var/lib/uptime-kuma")
          doc = "${../../docs/docker-migration.md}"
          # The commands of the section's root shell, not the look at the database.
          server.succeed(f"sed -n '/^### Uptime Kuma$/,/^### Containers/p' {doc} | sed -n '/^sudo -i$/,/^exit$/p' | sed '1d;$d' > /tmp/move.sh")
          server.succeed("grep -q '^  cp -a ' /tmp/move.sh && bash /tmp/move.sh")
          server.succeed(kuma_on)
          client.wait_until_succeeds(f"curl -sf --max-time 10 http://{address}:3001/", timeout=300)
          kuma("check")

      jellyfin_on = "/run/booted-system/specialisation/jellyfin/bin/switch-to-configuration test"
      jellyfin = f"http://{address}:8096"
      health = f"curl -sf --max-time 10 {jellyfin}/health | grep Healthy"
      client_auth = 'MediaBrowser Client="test", Device="client", DeviceId="client", Version="1"'

      def request(path, body=None, token=None, method=None):
          auth = client_auth + (f', Token="{token}"' if token else "")
          command = f"curl -sf --max-time 60 -H 'authorization: {auth}'"
          if method or body is not None:
              command += f" -X {method or 'POST'} -H 'content-type: application/json' -d '{json.dumps(body or {})}'"
          answer = client.succeed(f"{command} '{jellyfin}{path}'")
          return json.loads(answer) if answer.strip() else None

      def login():
          return request("/Users/AuthenticateByName", {"Username": "admin", "Pw": "correct-horse-battery"})["AccessToken"]

      def films(token):
          return {item["Name"]: item["Id"] for item in request("/Items?recursive=true&includeItemTypes=Movie", token=token)["Items"]}

      def groups():
          pid = server.succeed("systemctl show -p MainPID --value jellyfin.service").strip()
          return set(server.succeed(f"grep '^Groups:' /proc/{pid}/status").split()[1:])

      def gid(name):
          return server.succeed(f"getent group {name}").split(":")[2]

      with subtest("Jellyfin is off by default"):
          server.succeed(off)
          server.fail("systemctl cat jellyfin.service")
          server.fail("test -e /var/lib/jellyfin")
          check_port_closed(8096)

      with subtest("enabled with the NAS away: Jellyfin starts anyway"):
          client.succeed("systemctl stop nfs-server.service")
          before = listeners()
          server.succeed(jellyfin_on)
          server.wait_for_unit("jellyfin.service")
          client.wait_until_succeeds(health, timeout=600)
          # 111 is rpcbind, which the NFS client of the share brings; the firewall
          # keeps it in.
          new = public_ports(listeners() - before) - {111}
          assert new == {8096}, new
          assert reachable({111, 8096, 8920}) == {8096}
          server.succeed("ss -luln | grep -q ':7359 '")

      with subtest("another machine on the LAN finds the server"):
          client.succeed(
              "${pkgs.python3}/bin/python3 -c 'import socket;"
              " s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(20);"
              f' s.sendto(b"who is JellyfinServer?", ("{address}", 7359));'
              " print(s.recv(1024))' | grep Address"
          )

      with subtest("Jellyfin has the groups of the GPU and of the share"):
          wanted = {gid("render"), gid("video"), "3000"}
          assert wanted <= groups(), (wanted, groups())

      with subtest("no login is preset: the first visitor creates the administrator"):
          assert not request("/System/Info/Public")["StartupWizardCompleted"]
          client.wait_until_succeeds(f"curl -sf --max-time 30 {jellyfin}/Startup/User", timeout=120)
          request("/Startup/User", {"Name": "admin", "Password": "correct-horse-battery"})
          request("/Startup/Complete", method="POST")
          assert request("/System/Info/Public")["StartupWizardCompleted"]

      with subtest("films on the NAS, readable by the share's group only, are listed once it is back"):
          client.succeed(
              "install -d -m 0750 -g 3000 /srv/nas /srv/nas/films &&"
              " ${pkgs.ffmpeg-headless}/bin/ffmpeg -nostdin -loglevel error"
              " -f lavfi -i testsrc=duration=4:size=320x240:rate=10 -c:v mpeg2video /srv/nas/films/Disposable.mkv &&"
              " chgrp 3000 /srv/nas/films/Disposable.mkv && chmod 0640 /srv/nas/films/Disposable.mkv &&"
              # The start of the server exports /etc/exports only.
              " systemctl start nfs-server.service && exportfs -o ro,fsid=1,no_subtree_check '*:/srv/nas'"
          )
          token = login()
          request("/Library/VirtualFolders?name=Films&collectionType=movies&paths=%2Fmnt%2Fmedia%2Ffilms&refreshLibrary=true", token=token, method="POST")
          client.wait_until_succeeds(
              f"curl -sf --max-time 30 -H 'authorization: {client_auth}, Token=\"{token}\"' '{jellyfin}/Items?recursive=true&includeItemTypes=Movie&fields=MediaStreams'"
              # Listed before it is read, a film would be transcoded unscaled.
              " | grep Disposable | grep '\"Width\":320'",
              timeout=600,
          )
          server.succeed("findmnt -n -t nfs4 /mnt/media")

      with subtest("the CPU transcodes a film"):
          film = films(token)["Disposable"]
          client.succeed(
              f"curl -sf --max-time 300 -o out.ts '{jellyfin}/Videos/{film}/stream.ts?api_key={token}"
              f"&mediaSourceId={film}&videoCodec=h264&maxWidth=160&allowVideoStreamCopy=false'"
          )
          probed = client.succeed(
              "${pkgs.ffmpeg-headless}/bin/ffprobe -v error -select_streams v -show_entries stream=codec_name,width -of csv=p=0 out.ts"
          )
          assert "h264,160" in probed, probed

      with subtest("a media mount that is set: Jellyfin does not start without it"):
          server.succeed(off)
          client.succeed("systemctl stop nfs-server.service")
          # The switch reports the mount that failed.
          server.execute("/run/booted-system/specialisation/jellyfin-mounts/bin/switch-to-configuration test")
          server.succeed("systemctl cat jellyfin.service")
          server.fail("systemctl is-active jellyfin.service")
          server.fail("ss -ltnH | grep -q ':8096 '")
          client.succeed("systemctl start nfs-server.service && exportfs -o ro,fsid=1,no_subtree_check '*:/srv/nas'")
          server.wait_until_succeeds("systemctl start jellyfin.service", timeout=300)
          server.succeed("findmnt -n -t nfs4 /mnt/media")
          client.wait_until_succeeds(health, timeout=600)
          assert "Disposable" in films(login())

      with subtest("disabled: no listener, closed port, data and media kept"):
          server.succeed(off)
          server.fail("systemctl cat jellyfin.service")
          server.fail("ss -ltnH | grep -q ':8096 '")
          server.fail("ss -lunH | grep -q ':7359 '")
          server.succeed("test -s /var/lib/jellyfin/data/jellyfin.db")
          client.succeed("test -s /srv/nas/films/Disposable.mkv")
          check_port_closed(8096)

      with subtest("the data restored into an empty directory: the login and the library are back"):
          server.succeed("tar -C /var/lib/jellyfin --numeric-owner -cpf /tmp/jellyfin.tar . && rm -r /var/lib/jellyfin")
          server.succeed("install -d /var/lib/jellyfin && tar -C /var/lib/jellyfin --numeric-owner -xpf /tmp/jellyfin.tar")
          server.succeed(jellyfin_on)
          client.wait_until_succeeds(health, timeout=600)
          assert "Disposable" in films(login())

      unbound_on = "/run/booted-system/specialisation/unbound/bin/switch-to-configuration test"

      def dig(port, options=""):
          return client.succeed(f"dig +time=5 +tries=1 -p {port} {options} @{address} app.example A")

      with subtest("Unbound is off by default"):
          server.succeed(off)
          server.fail("systemctl cat unbound.service")
          client.fail(f"dig +time=3 +tries=1 -p 5335 @{address} app.example A")

      with subtest("enabled: Unbound answers another machine on port 5335 and opens nothing else"):
          before = listeners()
          server.succeed(unbound_on)
          server.wait_for_unit("unbound.service")
          assert "10.1.2.3" in dig(5335), dig(5335)
          assert "10.1.2.3" in dig(5335, "+tcp"), dig(5335, "+tcp")
          new = public_ports(listeners() - before)
          assert new == {5335}, new
          # The machine's own resolver is unchanged.
          server.fail("grep -q '^nameserver 127.0.0.1$' /etc/resolv.conf")

      with subtest("a public address is refused"):
          server.succeed("ip addr add 203.0.113.1/24 dev eth1")
          client.succeed("ip addr add 203.0.113.2/24 dev eth1")
          answer = client.succeed("dig +time=5 +tries=1 -b 203.0.113.2 -p 5335 @203.0.113.1 app.example A")
          assert "status: REFUSED" in answer and "10.1.2.3" not in answer, answer
          server.succeed("ip addr del 203.0.113.1/24 dev eth1")
          client.succeed("ip addr del 203.0.113.2/24 dev eth1")

      with subtest("disabled: no listener, closed port"):
          server.succeed(off)
          server.fail("systemctl cat unbound.service")
          server.fail("ss -lntuH | grep -q ':5335 '")
          server.succeed("test -s /var/lib/unbound/root.key")
          check_port_closed(5335)

      with subtest("port 5335 is taken: Unbound does not start, and says why"):
          server.succeed("systemd-run --collect --unit=holder ${pkgs.python3}/bin/python3 -m http.server 5335 -d /var/empty")
          server.wait_until_succeeds("curl -sf --max-time 5 http://localhost:5335/", timeout=60)
          # The switch reports the unit that failed.
          server.execute(unbound_on)
          server.wait_until_succeeds("journalctl -u unbound | grep 'Address already in use'", timeout=60)
          server.fail("systemctl is-active unbound.service")
          server.succeed(off)
          server.succeed("systemctl stop holder")

      adguard_on = "/run/booted-system/specialisation/adguard-unbound/bin/switch-to-configuration test"
      adguard_alone = "/run/booted-system/specialisation/adguard/bin/switch-to-configuration test"
      adguard_yaml = "/var/lib/private/AdGuardHome/AdGuardHome.yaml"

      def query(name, options=""):
          return client.succeed(f"dig +time=5 +tries=1 +short {options} @{address} {name} A").strip()

      def control(password, path, body=None):
          post = f" -H 'content-type: application/json' -d '{json.dumps(body)}'" if body else ""
          return client.succeed(f"curl -sf --max-time 30 -u admin:{password}{post} http://{address}:3080/control/{path}")

      def blocked():
          client.wait_until_succeeds(f"dig +time=5 +tries=1 +short @{address} ads.example A | grep -x 0.0.0.0", timeout=60)

      with subtest("AdGuard Home is off by default"):
          server.succeed(off)
          server.fail("systemctl cat adguardhome.service")
          server.fail("test -e /var/lib/private/AdGuardHome")
          client.fail(f"dig +time=3 +tries=1 @{address} app.example A")
          server.succeed("grep -q '^nameserver 127.0.0.53$' /etc/resolv.conf")
          check_port_closed(3080)

      with subtest("enabled: DNS and the web interface answer on the LAN, through Unbound"):
          # A container network's DNS that already holds port 53 keeps it until its
          # containers stop (docs/dns.md).
          server.succeed("docker rm -f web")
          server.wait_until_fails("pgrep -x aardvark-dns", timeout=60)
          before = listeners()
          server.succeed(adguard_on)
          server.wait_for_unit("adguardhome.service")
          client.wait_until_succeeds(f"dig +time=5 +tries=1 +short @{address} app.example A | grep -x 10.1.2.3", timeout=300)
          assert query("app.example", "+tcp") == "10.1.2.3"
          new = public_ports(listeners() - before)
          assert new == {53, 3080, 5335}, new
          # resolved has left port 53, and the machine still has a DNS server.
          server.fail("ss -lntuH | grep -q '127.0.0.53'")
          server.fail("grep -q '^nameserver 127.0.0.53$' /etc/resolv.conf")

      with subtest("containers still find each other by name, beside AdGuard Home on port 53"):
          server.succeed("docker run -d --name web2 vexos-test httpd -f -h /www")
          server.wait_until_succeeds("docker exec web2 nslookup web2.dns.podman", timeout=60)
          server.succeed("docker rm -f web2")

      with subtest("the login is the password made on the machine, and a rule blocks a name"):
          password = server.succeed("cat /var/lib/private/AdGuardHome/initial-password").strip()
          assert len(password) >= 20, len(password)
          client.fail(f"curl -sf --max-time 30 http://{address}:3080/control/status")
          client.fail(f"curl -sf --max-time 30 -u admin:wrong http://{address}:3080/control/status")
          assert json.loads(control(password, "status"))["running"]
          filters = json.loads(control(password, "filtering/status"))["filters"]
          assert [f["name"] for f in filters] == ["AdGuard DNS filter"], filters
          assert query("ads.example") == "10.1.2.4"
          control(password, "filtering/set_rules", {"rules": ["||ads.example^"]})
          blocked()

      with subtest("a public address gets no answer from AdGuard Home"):
          server.succeed("ip addr add 203.0.113.1/24 dev eth1")
          client.succeed("ip addr add 203.0.113.2/24 dev eth1")
          answer = client.execute("dig +time=3 +tries=1 -b 203.0.113.2 @203.0.113.1 app.example A")[1]
          assert "10.1.2.3" not in answer, answer
          server.succeed("ip addr del 203.0.113.1/24 dev eth1")
          client.succeed("ip addr del 203.0.113.2/24 dev eth1")

      with subtest("disabled: no listener, closed ports, resolved's stub back, data kept"):
          server.succeed(off)
          server.fail("systemctl cat adguardhome.service")
          server.fail("ss -lntuH | awk '{print $5}' | grep -v '^127' | grep -qE ':(53|3080)$'")
          server.succeed("grep -q '^nameserver 127.0.0.53$' /etc/resolv.conf")
          server.wait_until_succeeds("ss -lntH | grep -q '127.0.0.53%lo:53 '", timeout=60)
          server.succeed(f"test -s {adguard_yaml}")
          check_port_closed(3080)

      with subtest("enabled again without Unbound: password and rule are kept, the upstream is Quad9"):
          server.succeed(adguard_alone)
          server.wait_for_unit("adguardhome.service")
          blocked()
          assert json.loads(control(password, "status"))["running"]
          upstreams = json.loads(control(password, "dns_info"))["upstream_dns"]
          assert upstreams == ["https://dns10.quad9.net/dns-query"], upstreams
          assert json.loads(control(password, "dns_info"))["ratelimit"] == 0
          server.succeed(off)

      with subtest("port 53 is taken: AdGuard Home does not serve, and says why"):
          server.succeed(f"systemd-run --collect --unit=holder ${pkgs.python3}/bin/python3 -m http.server 53 --bind {address} -d /var/empty")
          server.wait_until_succeeds(f"curl -sf --max-time 5 http://{address}:53/", timeout=60)
          # The switch may report the unit that failed.
          server.execute(adguard_alone)
          server.wait_until_succeeds("journalctl -u adguardhome | grep 'address already in use'", timeout=120)
          client.fail(f"dig +time=3 +tries=1 @{address} ads.example A")
          server.succeed(off)
          server.succeed("systemctl stop holder")

      pihole_on = "/run/booted-system/specialisation/pihole/bin/switch-to-configuration test"

      def pihole_api(path, session=None, body=None):
          header = f" -H 'X-FTL-SID: {session}'" if session else ""
          post = f" -H 'content-type: application/json' -d '{json.dumps(body)}'" if body else ""
          return json.loads(client.succeed(f"curl -sf --max-time 30{header}{post} http://{address}:8053/api/{path}"))

      with subtest("Pi-hole is off by default"):
          server.succeed(off)
          server.fail("systemctl cat pihole-ftl.service")
          server.fail("test -e /var/lib/pihole")
          check_port_closed(8053)

      with subtest("enabled: DNS and the web interface answer on the LAN, and a listed name is blocked"):
          before = listeners()
          server.succeed(pihole_on)
          server.wait_for_unit("pihole-ftl.service")
          blocked()
          assert query("app.example") == "10.1.2.3"
          assert query("app.example", "+tcp") == "10.1.2.3"
          new = public_ports(listeners() - before)
          assert new == {53, 8053, 5335}, new
          server.fail("ss -lunH | grep -q ':123 '")

      with subtest("the list refresh does not run while Pi-hole is stopped, as in a backup"):
          server.wait_until_succeeds("systemctl show -p Result pihole-ftl-setup | grep success")
          server.succeed("systemctl stop pihole-ftl.service")
          server.fail("systemctl start pihole-ftl-setup.service")
          server.succeed("systemctl start pihole-ftl.service")
          blocked()

      with subtest("the login is the password made on the machine"):
          password = server.succeed("cut -d= -f2- /var/lib/pihole/web-password.env").strip()
          assert len(password) >= 20, len(password)
          client.fail(f"curl -sf --max-time 30 http://{address}:8053/api/stats/summary")
          client.fail(f"curl -sf --max-time 30 -H 'content-type: application/json' -d '{{\"password\":\"wrong\"}}' http://{address}:8053/api/auth")
          session = pihole_api("auth", body={"password": password})["session"]["sid"]
          assert pihole_api("stats/summary", session)["queries"]["total"] > 0
          pihole_api("domains/deny/exact", session, {"domain": "app.example"})
          client.wait_until_succeeds(f"dig +time=5 +tries=1 +short @{address} app.example A | grep -x 0.0.0.0", timeout=60)

      with subtest("a public address gets no answer from Pi-hole"):
          server.succeed("ip addr add 203.0.113.1/24 dev eth1")
          client.succeed("ip addr add 203.0.113.2/24 dev eth1")
          client.fail("dig +time=3 +tries=1 -b 203.0.113.2 @203.0.113.1 ads.example A")
          server.succeed("ip addr del 203.0.113.1/24 dev eth1")
          client.succeed("ip addr del 203.0.113.2/24 dev eth1")

      with subtest("disabled: no listener, closed ports, data kept"):
          server.succeed(off)
          server.fail("systemctl cat pihole-ftl.service")
          server.fail("ss -lntuH | awk '{print $5}' | grep -v '^127' | grep -qE ':(53|8053)$'")
          server.succeed("test -s /var/lib/pihole/gravity.db")
          client.fail(f"dig +time=3 +tries=1 @{address} ads.example A")
          check_port_closed(8053)

      with subtest("enabled again: the password and the denied name are still there"):
          server.succeed(pihole_on)
          server.wait_for_unit("pihole-ftl.service")
          client.wait_until_succeeds(f"dig +time=5 +tries=1 +short @{address} app.example A | grep -x 0.0.0.0", timeout=300)
          assert pihole_api("auth", body={"password": password})["session"]["valid"]
          server.succeed(off)

      ntfy_on = "/run/booted-system/specialisation/ntfy/bin/switch-to-configuration test"
      ntfy = f"http://{address}:2586"

      def messages(password):
          return client.succeed(f"curl -sf --max-time 30 -u admin:{password} '{ntfy}/alerts/json?poll=1'")

      with subtest("ntfy is off by default"):
          server.succeed(off)
          server.fail("systemctl cat ntfy-sh.service")
          server.fail("test -e /var/lib/private/ntfy-sh")
          check_port_closed(2586)

      with subtest("enabled: ntfy answers on the LAN and opens nothing else"):
          before = listeners()
          server.succeed(ntfy_on)
          server.wait_for_unit("ntfy-sh.service")
          client.wait_until_succeeds(f"curl -sf --max-time 10 {ntfy}/v1/health", timeout=120)
          new = public_ports(listeners() - before)
          assert new == {2586}, new

      with subtest("only the account made on the machine can publish and read"):
          ntfy_password = server.succeed("cat /var/lib/private/ntfy-sh/initial-password").strip()
          assert len(ntfy_password) >= 20, len(ntfy_password)

          def code(request):
              return client.succeed(f"curl -s --max-time 30 -o /dev/null -w '%{{http_code}}' {request}")

          assert code(f"-d anonymous {ntfy}/alerts") == "403"
          assert code(f"'{ntfy}/alerts/json?poll=1'") == "403"
          assert code(f"-u admin:wrong -d wrong {ntfy}/alerts") == "401"
          client.succeed(f"curl -sf --max-time 30 -u admin:{ntfy_password} -d disk-full {ntfy}/alerts")
          assert "disk-full" in messages(ntfy_password)
          # A file would be answered with a link to a name the client may not resolve.
          attached = code(f"-u admin:{ntfy_password} -H 'Filename: a.bin' -d x {ntfy}/alerts")
          assert attached == "400", attached

      with subtest("disabled: no listener, closed port, data kept"):
          server.succeed(off)
          server.fail("systemctl cat ntfy-sh.service")
          server.fail("ss -ltnH | grep -q ':2586 '")
          server.succeed("test -s /var/lib/private/ntfy-sh/auth.db")
          check_port_closed(2586)

      with subtest("enabled again: the password and the message are still there"):
          server.succeed(ntfy_on)
          client.wait_until_succeeds(f"curl -sf --max-time 10 {ntfy}/v1/health", timeout=120)
          assert "disk-full" in messages(ntfy_password)

      scrutiny_on = "/run/booted-system/specialisation/scrutiny/bin/switch-to-configuration test"
      scrutiny = f"http://{address}:8078/api"
      disk = "9a4d34b5-b2ee-51ef-8506-90eea09be417"

      def send(path, body):
          client.succeed(f"curl -sf --max-time 60 -H 'content-type: application/json' --data-binary {body} {scrutiny}/{path}")

      def summary():
          return json.loads(client.succeed(f"curl -sf --max-time 60 {scrutiny}/summary"))["data"]["summary"]

      with subtest("Scrutiny is off by default"):
          server.succeed(off)
          server.fail("systemctl cat scrutiny.service influxdb2.service smartd.service")
          server.fail("test -e /var/lib/private/scrutiny")
          check_port_closed(8078)

      with subtest("enabled: the web interface answers on the LAN, and InfluxDB only the machine"):
          before = listeners()
          server.succeed(scrutiny_on)
          server.wait_for_unit("scrutiny.service")
          client.wait_until_succeeds(f"curl -sf --max-time 10 {scrutiny}/health", timeout=300)
          new = public_ports(listeners() - before)
          assert new == {8078}, new
          server.wait_for_unit("smartd.service")

      with subtest("InfluxDB takes no password or token that every install has"):
          def code(request):
              return server.succeed(f"curl -s --max-time 30 -o /dev/null -w '%{{http_code}}' {request}")

          assert code("-X POST -u admin:password12345 http://127.0.0.1:8086/api/v2/signin") == "401"
          assert code("-H 'Authorization: Token scrutiny-default-admin-token' http://127.0.0.1:8086/api/v2/buckets") == "401"

      with subtest("the collector runs, and a disk it reports is listed"):
          # The first run comes by itself.
          server.wait_until_succeeds("journalctl -u scrutiny-collector | grep 'Finished Scrutiny Collector'", timeout=300)
          # The VM has no disk with SMART data: one is made up, as a collector sends it.
          client.succeed(
              "echo '" + json.dumps({"data": [{"scrutiny_uuid": disk, "wwn": "0x5000cca264eb01d7", "device_name": "sdz", "model_name": "Made up", "serial_number": "TEST1", "device_protocol": "ATA", "capacity": 1000}]}) + "' > register.json"
          )
          send("devices/register", "@register.json")
          # Read a minute ago, by the server's clock: a result from its future is
          # left out of the summary.
          read_at = int(server.succeed("date +%s")) - 60
          client.succeed(
              f"${pkgs.jq}/bin/jq --argjson now {read_at} '.local_time.time_t = $now'"
              " ${pkgs.scrutiny.src}/webapp/backend/pkg/models/testdata/smart-ata.json > smart.json"
          )
          send(f"device/{disk}/smart", "@smart.json")
          listed = summary()[disk]
          assert "smart" in listed, (listed, server.succeed("journalctl -u scrutiny --no-pager | grep -iE 'error|warn' | tail -20"))
          assert listed["smart"]["temp"] > 0, listed

      with subtest("the collector waits while a backup runs"):
          # It stops Scrutiny, and starts it again only once it is ending, as a
          # backup that was killed does.
          sw = "/run/current-system/sw/bin"
          server.succeed(
              "systemd-run --collect --unit=vexos-backup --service-type=oneshot --no-block"
              f" -p 'ExecStopPost={sw}/bash -c \"{sw}/sleep 45 && {sw}/systemctl start scrutiny.service\"'"
              f" {sw}/bash -c '{sw}/systemctl stop scrutiny.service; exec {sw}/sleep 900'"
          )
          server.wait_until_fails("systemctl is-active scrutiny.service", timeout=60)
          server.succeed("systemctl start --no-block scrutiny-collector.service && sleep 20")
          state = server.succeed("systemctl show -p SubState --value scrutiny-collector.service").strip()
          assert state == "start-pre", state
          server.succeed("systemctl stop --no-block vexos-backup.service && sleep 35")
          state = server.succeed("systemctl show -p SubState --value scrutiny-collector.service").strip()
          assert state == "start-pre", state
          server.wait_until_succeeds("systemctl show -p ActiveState --value scrutiny-collector.service | grep -x inactive", timeout=120)
          server.succeed("systemctl show -p Result --value scrutiny-collector.service | grep -x success")

      with subtest("the collector does not start Scrutiny while it is stopped, as in a backup"):
          server.succeed("systemctl stop scrutiny.service influxdb2.service")
          server.fail("timeout 120 systemctl start scrutiny-collector.service")
          server.fail("systemctl is-active scrutiny.service")
          server.fail("systemctl is-active influxdb2.service")
          server.succeed("systemctl start scrutiny.service")

      with subtest("disabled: no listener, closed port, data kept"):
          server.succeed(off)
          server.fail("systemctl cat scrutiny.service influxdb2.service smartd.service")
          server.fail("ss -ltnH | grep -qE ':(8078|8086) '")
          server.succeed("test -s /var/lib/private/scrutiny/scrutiny.db")
          server.succeed("test -s /var/lib/influxdb2/influxd.bolt")
          check_port_closed(8078)

      with subtest("enabled again: the disk and its results are still there"):
          server.succeed(scrutiny_on)
          client.wait_until_succeeds(f"curl -sf --max-time 10 {scrutiny}/health", timeout=300)
          assert summary()[disk]["smart"]["temp"] > 0, summary()
    '';
  }
)
