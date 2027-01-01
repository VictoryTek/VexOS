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
            name = "gone";
            source = "/mnt/src/media/";
            destination = "/mnt/gone/media/";
            schedule = null;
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
        for job in ["media", "system-disk", "gone", "dataset"]:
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
