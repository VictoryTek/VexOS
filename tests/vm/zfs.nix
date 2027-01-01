# A ZFS pool on a headless server, with Jellyfin's media on it
# (docs/adr/0030-zfs-pools.md). The pool is listed before it exists, so the
# first boot is the one with its disks missing.
{ pkgs, vexos }:
let
  state = builtins.fromJSON (builtins.readFile ../fixtures/server-zfs/vexos.json) // {
    services.jellyfin = {
      enable = true;
      mediaMounts = [ "/tank/media" ];
    };
  };
in
pkgs.testers.runNixOSTest {
  name = "vexos-zfs";

  nodeDefaults = ./role-defaults.nix;
  nodes.server = {
    imports = vexos.vexosModules {
      hardware = ../stub-hardware.nix;
      inherit state;
    };
    virtualisation = {
      memorySize = 4096;
      # Jellyfin refuses to start with less than 2 GiB free.
      diskSize = 8192;
      cores = 2;
      # The serial names the disk in /dev/disk/by-id.
      emptyDiskImages =
        map
          (serial: {
            size = 1024;
            driveConfig.deviceExtraOpts.serial = serial;
          })
          [
            "zfsa"
            "zfsb"
          ];
    };
  };

  testScript = ''
    import shlex

    a = "/dev/disk/by-id/virtio-zfsa"
    b = "/dev/disk/by-id/virtio-zfsb"
    vexctl = "vexctl zfs"

    def jellyfin_starts_on_the_pool():
        server.wait_for_unit("zfs-import-tank.service")
        server.wait_for_unit("jellyfin.service")
        server.succeed("mountpoint -q /tank && mountpoint -q /tank/media")
        server.succeed("test -e /tank/media/marker")
        server.wait_for_open_port(8096)
        server.fail("journalctl -u jellyfin -b | grep -q core-dump")

    server.start()
    server.wait_for_unit("multi-user.target", timeout=600)

    with subtest("the marker vexctl reads to defer enabling ZFS to the next boot"):
        server.succeed("test -e /run/current-system/etc/systemd/system/zfs-mount.service")

    with subtest("the configured host id"):
        assert server.succeed("hostid").strip() == "9f3c1a7e"

    with subtest("a pool that is not there: Jellyfin does not start"):
        server.wait_until_succeeds("systemctl is-failed zfs-import-tank.service", timeout=180)
        server.wait_until_succeeds(
            "systemctl show -P AssertResult jellyfin.service | grep -x no", timeout=60
        )
        server.fail("systemctl is-active jellyfin.service")
        server.fail("test -e /tank/media")

    with subtest("create a mirror, listed in the state file"):
        server.succeed("mkdir -p /etc/nixos")
        server.succeed(
            "echo "
            + shlex.quote('${
              builtins.toJSON (
                removeAttrs state [
                  "$schema"
                  "services"
                ]
              )
            }')
            + " > /etc/nixos/vexos.json"
        )
        # zpool alone would take this disk, and the filesystem in its partition.
        server.succeed(f"echo ',,83' | sfdisk --label dos {a}")
        server.succeed(f"udevadm settle && mkfs.ext4 -q {a}-part1")
        server.fail(f"{vexctl} create tank mirror {a} {b}")
        server.succeed(f"echo y | vex disk-wipe {a}")
        server.succeed(f"{vexctl} create tank mirror {a} {b}")
        server.succeed("zpool status tank | grep mirror-0")
        server.succeed("grep -q tank /etc/nixos/vexos.json")
        server.succeed("zfs get -H -o value compression tank | grep -x lz4")
        server.succeed("zfs create tank/media && touch /tank/media/marker")

    with subtest("the pool and Jellyfin come back after a reboot"):
        server.shutdown()
        server.start()
        jellyfin_starts_on_the_pool()

    with subtest("monthly scrub of the listed pools"):
        server.succeed("systemctl cat zfs-scrub.timer")
        server.succeed("systemctl start zfs-scrub.service")
        server.wait_until_succeeds("zpool status tank | grep 'scrub repaired'", timeout=120)


    with subtest("the recipes"):
        recipes = server.succeed("vex --list")
        for name in ["zfs-create", "zfs-import", "zfs-destroy", "zfs-replace", "disk-wipe"]:
            assert name in recipes, recipes
        server.succeed("vex disks | grep virtio-zfsa")
        server.succeed("vex zfs-status | grep mirror-0")
        server.succeed(f"vex zfs-detach tank {b}")
        server.fail("zpool status tank | grep mirror-0")
        server.succeed(f"echo y | vex disk-wipe {b}")
        server.succeed(f"vex zfs-attach tank {a} {b}")
        server.wait_until_succeeds("zpool status tank | grep mirror-0", timeout=60)
        server.fail(f"{vexctl} create other {a}")

    with subtest("export keeps the data, import brings it back"):
        server.succeed("systemctl stop jellyfin.service")
        server.succeed(f"{vexctl} export tank")
        server.fail("mountpoint -q /tank")
        server.fail("grep -q tank /etc/nixos/vexos.json")
        server.succeed(f"{vexctl} import tank")
        server.succeed("test -e /tank/media/marker")

    with subtest("destroy"):
        server.fail(f"echo tan | {vexctl} destroy tank")
        server.succeed(f"echo tank | {vexctl} destroy tank")
        assert server.succeed("zpool list -H -o name").strip() == ""
  '';
}
