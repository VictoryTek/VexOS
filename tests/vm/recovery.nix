# The recovery rehearsal of docs/recovery.md: every service is backed up to a
# separate disk and restored on a second, clean machine. The command blocks of
# that page are what runs.
{ pkgs, vexos }:
pkgs.testers.runNixOSTest (
  let
    fixture = builtins.fromJSON (builtins.readFile ../fixtures/server-headless/vexos.json);

    # The page's password file, made by the test on each machine.
    password = "/root/restic-password";

    machine = {
      imports = vexos.vexosModules {
        hardware = ../stub-hardware.nix;
        state = fixture // {
          services = {
            cockpit.enable = true;
            dockhand.enable = true;
            jellyfin.enable = true;
            nginx-proxy-manager.enable = true;
            uptime-kuma.enable = true;
          };
          backup = {
            repository = "/mnt/backup/restic";
            passwordFile = password;
          };
        };
      };
      virtualisation = {
        memorySize = 4096;
        cores = 2;
        diskSize = 16384;
        # The backup disk, /dev/vdb.
        emptyDiskImages = [ 2048 ];
      };
      # `vex` runs its recipes there; an installed machine has it.
      systemd.tmpfiles.rules = [ "d /etc/nixos 0755 root root -" ];
      environment.systemPackages = [
        (import ./kuma-client.nix pkgs)
      ];
    };
  in
  {
    name = "vexos-recovery";

    nodeDefaults = ./role-defaults.nix;

    nodes.old = machine;

    # A new install does not have to give a service the number it had before.
    nodes.spare = {
      imports = [ machine ];
      users.users.jellyfin.uid = 870;
      users.groups.jellyfin.gid = 870;
    };

    testScript = ''
      import json

      doc = "${../../docs/recovery.md}"
      auth = 'MediaBrowser Client="test", Device="test", DeviceId="test", Version="1"'
      jellyfin = "http://localhost:8096"
      kuma_data = "/var/lib/private/uptime-kuma"
      markers = ["/var/lib/dockhand/marker", "/var/lib/nginx-proxy-manager/data/marker"]
      units = "jellyfin uptime-kuma podman-dockhand podman-nginx-proxy-manager samba-smbd"

      def backed_up(machine):
          listed = json.loads(machine.succeed("vexctl backup list --json"))
          return {s["service"] for s in listed["snapshots"]}

      def block(machine, heading):
          """The bash block of the page's section `heading`, as a script."""
          path = "/tmp/block.sh"
          machine.succeed(
              f"sed -n '/^## {heading}$/,/^## [^{heading[0]}]/p' {doc} |"
              f" sed -n '/^```bash$/,/^```$/p' | sed '/^```/d' > {path} && test -s {path}"
          )
          return f"bash -e {path}"

      def request(machine, path, body=None, token=None):
          header = auth + (f', Token="{token}"' if token else "")
          command = f"curl -sf --max-time 60 -H 'authorization: {header}'"
          if body is not None:
              command += f" -H 'content-type: application/json' -d '{json.dumps(body)}'"
          answer = machine.succeed(f"{command} '{jellyfin}{path}'")
          return json.loads(answer) if answer.strip() else None

      def services_up(machine):
          machine.wait_for_unit("jellyfin.service")
          machine.wait_for_unit("uptime-kuma.service")
          machine.wait_until_succeeds(f"curl -sf --max-time 10 {jellyfin}/health | grep Healthy", timeout=600)
          machine.wait_until_succeeds("journalctl -b -u uptime-kuma | grep 'SERVER.*Listening on'", timeout=300)
          machine.wait_until_succeeds("curl -sf --max-time 10 http://localhost:3001/", timeout=300)
          # The files the backup asks for, and the ports of the other three.
          for port in [81, 445, 8073]:
              machine.wait_for_open_port(port, timeout=600)
          machine.wait_until_succeeds("test -s /var/lib/nginx-proxy-manager/data/database.sqlite", timeout=300)
          machine.wait_until_succeeds("test -s /var/lib/dockhand/db/dockhand.db", timeout=300)

      def login(machine):
          user = {"Username": "admin", "Pw": "correct-horse-battery"}
          return request(machine, "/Users/AuthenticateByName", user)["AccessToken"]

      def libraries(machine, token):
          return [f["Name"] for f in request(machine, "/Library/VirtualFolders", token=token)]

      def mount_backup_disk(machine):
          machine.succeed("mkdir -p /mnt/backup && mount /dev/vdb /mnt/backup")

      def prepare(machine):
          machine.succeed(
              "mkfs.ext4 -q /dev/vdb && install -m 0600 /dev/null /root/restic-password &&"
              " echo disposable-rehearsal > /root/restic-password"
          )

      def check_restored(spare):
          assert libraries(spare, login(spare)) == ["Films"]
          spare.succeed("timeout 300 kuma http://localhost:3001 check")
          spare.succeed('test -z "$(find /var/lib/jellyfin ! -user jellyfin -o ! -group jellyfin)"')
          owner = spare.succeed(f"stat -c %u:%g {kuma_data}").strip()
          spare.succeed(f'test -z "$(find {kuma_data} -printf "%U:%G\\n" | grep -vx {owner})"')
          for marker in markers:
              spare.succeed(f"grep -x kept {marker}")
          spare.succeed("net conf showshare films | grep /srv/films")
          spare.succeed("pdbedit -L | grep '^root:'")
          # The running NFS server has read the restored export.
          spare.succeed("exportfs -v | grep 192.0.2.7")

      old.start()
      old.wait_for_unit("multi-user.target")
      services_up(old)

      with subtest("data to lose: an administrator, a library and two monitors"):
          old.wait_until_succeeds(f"curl -sf --max-time 30 {jellyfin}/Startup/User", timeout=120)
          request(old, "/Startup/User", {"Name": "admin", "Password": "correct-horse-battery"})
          old.succeed(f"curl -sf -X POST '{jellyfin}/Startup/Complete'")
          old.succeed("install -d /srv/films")
          old.succeed(
              f"curl -sf -X POST -H 'authorization: {auth}, Token=\"{login(old)}\"'"
              f" '{jellyfin}/Library/VirtualFolders?name=Films&collectionType=movies&paths=%2Fsrv%2Ffilms'"
          )
          old.succeed("timeout 300 kuma http://localhost:3001 setup")

      with subtest("data of the other services: files, a share and its password"):
          for marker in markers:
              old.succeed(f"echo kept > {marker}")
          old.succeed("echo '/srv/films 192.0.2.7(ro)' > /etc/exports.d/films.exports && exportfs -ra")
          old.succeed("net conf addshare films /srv/films")
          old.succeed("printf 'secret-pw\\nsecret-pw\\n' | smbpasswd -s -a root")

      with subtest("the backup disk is not mounted: nothing is written, nothing stops"):
          prepare(old)
          old.succeed("mkdir -p /mnt/backup")
          since = old.succeed(f"systemctl show -p ActiveEnterTimestampMonotonic {units}")
          old.fail(block(old, "Create the repository"))
          old.fail(block(old, "Back up"))
          old.succeed('test -z "$(ls -A /mnt/backup)"')
          assert since == old.succeed(f"systemctl show -p ActiveEnterTimestampMonotonic {units}")

      with subtest("an empty data directory, as with its disk missing, is not backed up"):
          mount_backup_disk(old)
          old.succeed(block(old, "Create the repository"))
          old.succeed("mount -t tmpfs none /var/lib/jellyfin")
          old.fail(block(old, "Back up"))
          old.succeed("umount /var/lib/jellyfin")
          saved = backed_up(old)
          assert saved == {"cockpit", "dockhand", "nginx-proxy-manager", "uptime-kuma"}, saved

      with subtest("the backup is taken and the services run again"):
          old.succeed(block(old, "Back up"))
          services_up(old)
          assert "jellyfin" in backed_up(old)
          old.succeed("systemctl list-timers vexos-backup.timer | grep vexos-backup")
          uid = old.succeed("id -u jellyfin").strip()
          old.succeed("tar -C /mnt/backup -cf /tmp/shared/repository.tar restic")
          old.shutdown()

      spare.start()
      spare.wait_for_unit("multi-user.target")
      services_up(spare)

      with subtest("restored on a clean machine: owners, logins, library and monitors"):
          assert spare.succeed("id -u jellyfin").strip() == "870" != uid
          assert request(spare, "/System/Info/Public")["StartupWizardCompleted"] is False
          spare.succeed("install -d /srv/films")
          prepare(spare)
          mount_backup_disk(spare)
          spare.succeed("tar -C /mnt/backup -xf /tmp/shared/repository.tar")
          since = spare.succeed(f"systemctl show -p ActiveEnterTimestampMonotonic {units}")
          # A restore that cannot read the backup changes nothing.
          spare.succeed("cp /root/restic-password /root/right && echo wrong > /root/restic-password")
          spare.fail(block(spare, "Restore"))
          spare.succeed("mv /root/right /root/restic-password")
          # A data directory that is a mount point is left alone, services running.
          spare.succeed("mount --bind /var/lib/jellyfin /var/lib/jellyfin")
          spare.fail(block(spare, "Restore"))
          spare.succeed("umount /var/lib/jellyfin")
          assert since == spare.succeed(f"systemctl show -p ActiveEnterTimestampMonotonic {units}")
          assert request(spare, "/System/Info/Public")["StartupWizardCompleted"] is False
          # A later snapshot without the tag, as a failed backup leaves, is passed over.
          spare.succeed(
              "mkdir -p /tmp/partial && restic -r /mnt/backup/restic --password-file /root/restic-password"
              " backup --tag jellyfin /var/lib/jellyfin/config"
          )
          for _ in range(2):
              # Run again, as after a mistake, it restores the same.
              spare.succeed(block(spare, "Restore"))
              for name in ["cockpit", "dockhand", "nginx-proxy-manager"]:
                  spare.succeed(f"vex restore-service {name}")
              services_up(spare)
              check_restored(spare)

      with subtest("the restored data survives a reboot"):
          spare.shutdown()
          spare.start()
          services_up(spare)
          assert libraries(spare, login(spare)) == ["Films"]
          spare.succeed("timeout 300 kuma http://localhost:3001 check")
    '';
  }
)
