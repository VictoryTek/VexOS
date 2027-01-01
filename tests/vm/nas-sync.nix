# NAS sync jobs on a headless server (docs/adr/0032-nas-sync-jobs.md): a mirror
# with its kept copies, and the runs refused because they would lose data or
# fill the system disk.
{ pkgs, vexos }:
let
  inherit (pkgs) lib;

  tmpfs = options: {
    device = "tmpfs";
    fsType = "tmpfs";
    inherit options;
  };
in
pkgs.testers.runNixOSTest {
  name = "vexos-nas-sync";

  nodeDefaults = ./role-defaults.nix;

  nodes.server = {
    imports = vexos.vexosModules {
      hardware = ../stub-hardware.nix;
      state = builtins.fromJSON (builtins.readFile ../fixtures/server-headless/vexos.json) // {
        storage.nasSync = [
          {
            name = "media";
            source = "/mnt/src/media/";
            destination = "/mnt/dst/media/";
            keepDeletedDays = 30;
            keepDeletedDir = "/mnt/dst/deleted";
          }
          {
            name = "system-disk";
            source = "/mnt/src/media/";
            destination = "/srv/copy/";
            schedule = null;
          }
          {
            name = "dataset";
            source = "/tank/media/";
            destination = "/mnt/dst/tank/";
            schedule = null;
          }
          {
            name = "link";
            source = "/mnt/src/link";
            destination = "/mnt/dst/link/";
            schedule = null;
          }
          {
            name = "pool";
            source = "/storage/media/";
            destination = "/mnt/dst/pool/";
            schedule = null;
          }
          {
            name = "gone";
            source = "/mnt/src/media/";
            destination = "/mnt/gone/media/";
            schedule = null;
          }
        ];
        storage.mergerfs.disks = [
          {
            name = "disk1";
            uuid = "11111111-1111-4111-8111-111111111111";
          }
          {
            name = "disk2";
            uuid = "22222222-2222-4222-8222-222222222222";
          }
        ];
        storage.zfs = {
          enable = true;
          hostId = "9f3c1a7e";
          pools = [ "tank" ];
        };
      };
    };
    virtualisation.memorySize = 2048;
    virtualisation.emptyDiskImages = [ 512 ];
    # The test VM replaces `fileSystems`.
    virtualisation.fileSystems = {
      "/mnt/src" = tmpfs [ "mode=755" ];
      "/mnt/dst" = tmpfs [ "mode=755" ];
      "/mnt/disk1" = tmpfs [ "mode=755" ];
      "/mnt/disk2" = tmpfs [ "mode=755" ];
      "/storage" = {
        device = "/mnt/disk1:/mnt/disk2";
        fsType = "fuse.mergerfs";
        options = [
          "x-systemd.requires-mounts-for=/mnt/disk1"
          "x-systemd.requires-mounts-for=/mnt/disk2"
        ];
      };
      "/mnt/gone" = {
        device = "/dev/disk/by-label/gone";
        fsType = "ext4";
        options = [
          "nofail"
          "x-systemd.device-timeout=5"
        ];
      };
    };
  };

  testScript = ''
    def refused(job, reason):
        server.fail(f"systemctl start nas-sync-{job}.service")
        server.succeed(f"journalctl -u nas-sync-{job}.service | grep -F {reason!r}")
        server.wait_until_succeeds(
            f"journalctl | grep -F 'notify-failure@nas-sync-{job}.service'", timeout=60
        )


    server.wait_for_unit("multi-user.target", timeout=600)

    with subtest("a scheduled job has a timer, a job without a schedule none"):
        server.succeed("systemctl is-active nas-sync-media.timer")
        server.fail("systemctl cat nas-sync-gone.timer")

    with subtest("a listed ZFS pool that is not imported is refused"):
        server.succeed("mkdir -p /mnt/src/media && echo m >/mnt/src/media/m")
        refused("media", "the ZFS pool tank is not imported")
        server.fail("test -e /mnt/dst/media")
        server.succeed("zpool create tank /dev/vdb && zfs create tank/media")

    with subtest("a run mirrors the source and keeps what it deletes"):
        server.succeed("rm /mnt/src/media/m")
        server.succeed("mkdir -p /mnt/src/media/tv && echo one >/mnt/src/media/tv/a")
        server.succeed("mkdir -p /mnt/dst/media && echo old >/mnt/dst/media/extra")
        server.succeed(
            "mkdir -p /mnt/dst/deleted/2000-01-01_000000_abcdef /mnt/dst/deleted/mine"
        )
        server.succeed("vex nas-sync-now media")
        server.succeed("grep -x one /mnt/dst/media/tv/a")
        server.fail("test -e /mnt/dst/media/extra")
        server.succeed("grep -x old /mnt/dst/deleted/*_*_*/extra")
        # Only dated folders older than the window are removed.
        server.fail("test -e /mnt/dst/deleted/2000-01-01_000000_abcdef")
        server.succeed("test -d /mnt/dst/deleted/mine")

    with subtest("status lists every job"):
        out = server.succeed("vex nas-sync-status")
        for job in ["media", "system-disk", "gone", "dataset", "link", "pool"]:
            assert f"nas-sync-{job}.service" in out, out

    with subtest("a destination on the system disk is refused"):
        refused("system-disk", "is on the system disk")
        server.fail("test -e /srv/copy")
        # Another mount of the same filesystem, as a Btrfs subvolume is.
        server.succeed("mkdir -p /var/other /srv/copy && mount --bind /var/other /srv/copy")
        refused("system-disk", "is on the system disk")
        server.fail("test -e /var/other/tv")

    with subtest("a disk that is not mounted is refused"):
        refused("gone", "/mnt/gone is not mounted")
        server.fail("test -e /mnt/gone/media")

    with subtest("a mirror of the pool needs every disk it saw before"):
        server.succeed("mkdir /mnt/disk1/media && echo p >/mnt/disk1/media/p")
        server.succeed("systemctl start nas-sync-pool.service")
        server.succeed("grep -x p /mnt/dst/pool/p")
        # As after a replaced disk: the last run saw one that the pool lacks.
        disks = "/var/lib/vexos/nas-sync-pool.disks"
        server.succeed(f"echo 33333333-3333-4333-8333-333333333333 >>{disks}")
        refused("pool", "a pool disk was replaced or removed")
        server.succeed(f"rm {disks} && systemctl start nas-sync-pool.service")
        server.succeed("mkdir -p /var/lib/vexos && touch /var/lib/vexos/snapraid-recovering")
        refused("pool", "a SnapRAID recovery is not finished")
        server.succeed("rm /var/lib/vexos/snapraid-recovering && umount -l /mnt/disk2")
        refused("pool", "/mnt/disk2 is not mounted")

    with subtest("a symlink source without a trailing slash is refused"):
        server.succeed("ln -s media /mnt/src/link")
        refused("link", "is a symlink")
        server.fail("test -e /mnt/dst/link")

    with subtest("a ZFS dataset below the source that is not mounted is refused"):
        server.succeed("zfs create tank/media/films && echo f >/tank/media/films/f")
        server.succeed("echo m >/tank/media/m")
        server.succeed("systemctl start nas-sync-dataset.service")
        server.succeed("zfs unmount tank/media/films")
        refused("dataset", "/tank/media/films is not mounted")
        server.succeed("grep -x f /mnt/dst/tank/films/f")

    with subtest("a symlink that leads into the source is refused"):
        server.succeed("mv /mnt/dst/media /mnt/dst/real")
        server.succeed("ln -s /mnt/src/media /mnt/dst/media")
        refused("media", "lead inside one another")
        server.succeed("rm /mnt/dst/media && mv /mnt/dst/real /mnt/dst/media")

    with subtest("an empty source leaves the copy alone"):
        server.succeed("rm -r /mnt/src/media/tv && mkdir /mnt/src/media/lost+found")
        refused("media", "is empty")
        server.succeed("grep -x one /mnt/dst/media/tv/a")
  '';
}
