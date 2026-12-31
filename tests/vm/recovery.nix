# The recovery rehearsal of docs/recovery.md: Uptime Kuma and Jellyfin are
# backed up to a separate disk and restored on a second, clean machine. The
# command blocks of that page are what runs.
{ pkgs, vexos }:
pkgs.testers.runNixOSTest (
  let
    fixture = builtins.fromJSON (builtins.readFile ../fixtures/server-headless/vexos.json);

    machine = {
      imports = vexos.vexosModules {
        hardware = ../stub-hardware.nix;
        state = fixture // {
          services = {
            jellyfin.enable = true;
            uptime-kuma.enable = true;
          };
        };
      };
      virtualisation = {
        memorySize = 3072;
        cores = 2;
        diskSize = 8192;
        # The backup disk, /dev/vdb.
        emptyDiskImages = [ 2048 ];
      };
      environment.systemPackages = [
        pkgs.restic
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

      def block(machine, heading):
          """The bash block of the page's section `heading`, as a script."""
          path = "/tmp/block.sh"
          machine.succeed(
              f"sed -n '/^## {heading}$/,/^## [^{heading[0]}]/p' {doc} |"
              f" sed -n '/^```bash$/,/^```$/p' | sed '/^```/d' > {path} && test -s {path}"
          )
          return f"bash {path}"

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

      with subtest("the backup disk is not mounted: nothing is written, nothing stops"):
          prepare(old)
          old.succeed("mkdir -p /mnt/backup")
          since = old.succeed("systemctl show -p ActiveEnterTimestampMonotonic jellyfin uptime-kuma")
          old.fail(block(old, "Set up the repository"))
          old.fail(block(old, "Back up"))
          old.succeed('test -z "$(ls -A /mnt/backup)"')
          assert since == old.succeed("systemctl show -p ActiveEnterTimestampMonotonic jellyfin uptime-kuma")

      with subtest("an empty data directory, as with its disk missing, is not backed up"):
          mount_backup_disk(old)
          old.succeed(block(old, "Set up the repository"))
          old.succeed("mount -t tmpfs none /var/lib/jellyfin")
          old.fail(block(old, "Back up"))
          old.succeed("umount /var/lib/jellyfin")
          assert json.loads(old.succeed("RESTIC_PASSWORD_FILE=/root/restic-password restic -r /mnt/backup/restic snapshots --json")) == []

      with subtest("the backup is taken and the services run again"):
          old.succeed(block(old, "Back up"))
          services_up(old)
          uid = old.succeed("id -u jellyfin").strip()
          old.succeed("tar -C /mnt/backup -cf /tmp/shared/repository.tar restic")
          old.shutdown()

      spare.start()
      spare.wait_for_unit("multi-user.target")
      services_up(spare)

      with subtest("restored on a clean machine: owners, logins, library and monitors"):
          assert spare.succeed("id -u jellyfin").strip() == "870" != uid
          assert request(spare, "/System/Info/Public")["StartupWizardCompleted"] is False
          prepare(spare)
          mount_backup_disk(spare)
          spare.succeed("tar -C /mnt/backup -xf /tmp/shared/repository.tar")
          # A restore that cannot read the backup changes no data.
          spare.succeed("cp /root/restic-password /root/right && echo wrong > /root/restic-password")
          spare.fail(block(spare, "Restore"))
          spare.fail("systemctl is-active jellyfin")
          spare.fail("systemctl is-active uptime-kuma")
          spare.succeed("mv /root/right /root/restic-password && systemctl start jellyfin uptime-kuma")
          services_up(spare)
          assert request(spare, "/System/Info/Public")["StartupWizardCompleted"] is False
          # A data directory that is a mount point is left alone, services running.
          spare.succeed("mount --bind /var/lib/jellyfin /var/lib/jellyfin")
          spare.fail(block(spare, "Restore"))
          spare.succeed("umount /var/lib/jellyfin && systemctl is-active jellyfin && systemctl is-active uptime-kuma")
          # A later snapshot without the tag, as a failed backup leaves, is passed over.
          spare.succeed(
              "mkdir -p /tmp/partial && RESTIC_PASSWORD_FILE=/root/restic-password restic -r /mnt/backup/restic"
              " backup /var/lib/jellyfin/config /var/lib/private/uptime-kuma"
          )
          spare.succeed(block(spare, "Restore"))
          services_up(spare)
          check_restored(spare)
          # Run again, as after a mistake, it restores the same.
          spare.succeed(block(spare, "Restore"))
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
