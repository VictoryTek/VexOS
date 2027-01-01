# A mergerfs pool with SnapRAID parity on a headless server
# (docs/adr/0031-mergerfs-snapraid.md). The disks join through vexctl, and each
# change is activated by switching to a system built for the lists it leaves.
{ pkgs, vexos }:
let
  inherit (pkgs) lib;

  # The systems are built beforehand, so the test gives each new filesystem the
  # UUID its system expects.
  uuid = n: "0000000${toString n}-0000-4000-8000-000000000000";
  disk = name: n: {
    inherit name;
    uuid = uuid n;
  };
  disk1 = disk "disk1" 1;
  disk2 = disk "disk2" 2;
  parity1 = disk "parity1" 3;
  parity2 = disk "parity2" 4;

  fixture = builtins.fromJSON (builtins.readFile ../fixtures/server-headless/vexos.json);

  pool =
    lists:
    let
      # The test's disks are far below the default.
      mergerfs = lists // {
        minFreeSpace = "16M";
      };
      real =
        (vexos.mkVexosSystem {
          hardware = ../stub-hardware.nix;
          state = fixture // {
            storage = { inherit mergerfs; };
          };
        }).config.fileSystems;
    in
    {
      vexos.storage.mergerfs = mergerfs;
      # The test VM replaces `fileSystems`, so it takes the pool's entries from
      # the state file's system.
      virtualisation.fileSystems = lib.mapAttrs (_: f: { inherit (f) device fsType options; }) (
        lib.filterAttrs (name: _: name == "/storage" || lib.hasPrefix "/mnt/" name) real
      );
    };

  full = {
    disks = [
      disk1
      disk2
    ];
    parity = [ parity1 ];
  };

  vm = {
    imports = vexos.vexosModules {
      hardware = ../stub-hardware.nix;
      state = fixture;
    };
    virtualisation = {
      memorySize = 2048;
      cores = 2;
    };
    system.switch.enable = true;
  };
in
pkgs.testers.runNixOSTest {
  name = "vexos-mergerfs";

  nodeDefaults = ./role-defaults.nix;

  nodes.server = {
    imports = [ vm ];
    # The serial names the disk in /dev/disk/by-id.
    virtualisation.emptyDiskImages =
      lib.mapAttrsToList
        (serial: size: {
          inherit size;
          driveConfig.deviceExtraOpts.serial = serial;
        })
        {
          mga = 512;
          mgb = 512;
          mgc = 1024;
          mgd = 512;
        };
    specialisation.one.configuration = pool { disks = [ disk1 ]; };
    specialisation.two.configuration = pool {
      disks = [
        disk1
        disk2
      ];
    };
    specialisation.full.configuration = pool full;
    specialisation.removed.configuration = pool (full // { disks = [ disk1 ]; });
    specialisation.double.configuration = pool {
      disks = [ disk1 ];
      parity = [
        parity1
        parity2
      ];
    };
  };

  # A machine that boots with every disk of its pool gone.
  nodes.degraded = {
    imports = [
      vm
      (pool full)
    ];
  };

  testScript = ''
    import shlex

    a, b, c, d = [f"/dev/disk/by-id/virtio-mg{x}" for x in "abcd"]


    def switch(name):
        server.succeed(
            f"/run/booted-system/specialisation/{name}/bin/switch-to-configuration test >&2"
        )


    def set_uuid(dev, n):
        old = server.succeed(f"blkid -p -s UUID -o value {dev}").strip()
        new = f"0000000{n}-0000-4000-8000-000000000000"
        server.succeed(f"tune2fs -U {new} {dev}")
        # The state file holds the UUID vexctl read.
        server.succeed(f"sed -i s/{old}/{new}/ /etc/nixos/vexos.json")
        server.succeed("udevadm trigger && udevadm settle")


    start_all()
    server.wait_for_unit("multi-user.target", timeout=600)

    with subtest("no pool: nothing mounted, the first recipes only"):
        server.fail("mountpoint -q /storage")
        recipes = server.succeed("vex --list")
        assert "mergerfs-add" in recipes and "snapraid-sync" not in recipes, recipes
        server.succeed("mkdir -p /etc/nixos")
        server.succeed(
            "echo " + shlex.quote('${builtins.toJSON fixture}') + " > /etc/nixos/vexos.json"
        )

    with subtest("add formats an empty disk only"):
        server.succeed(f"mkfs.ext4 -q -F {d}")
        server.fail(f"vexctl mergerfs add {d}")
        server.succeed(f"echo y | vex disk-wipe {d}")
        server.succeed(f"vexctl mergerfs add {a}")
        server.succeed(f"blkid -s UUID -o value {a} | xargs -I @ grep -q @ /etc/nixos/vexos.json")
        set_uuid(a, 1)
        switch("one")
        server.succeed("mountpoint -q /mnt/disk1 && mountpoint -q /storage")
        server.succeed("echo one > /storage/first")
        server.succeed("test -e /mnt/disk1/first")

    with subtest("a second disk and parity join the mounted pool"):
        server.succeed(f"vexctl mergerfs add {b}")
        set_uuid(b, 2)
        # Not mounted yet, so what it may hold cannot be cleared.
        server.fail(f"vexctl mergerfs add {c} --parity")
        switch("two")
        server.succeed(f"vexctl mergerfs add {c} --parity")
        set_uuid(c, 3)
        switch("full")
        server.succeed("echo two > /mnt/disk2/second")
        server.succeed("grep -x one /storage/first && grep -x two /storage/second")
        server.succeed("vex mergerfs-status | grep -w /mnt/disk2")

    with subtest("sync and scrub"):
        server.succeed("vex snapraid-sync")
        server.succeed("test -s /mnt/parity1/snapraid.parity")
        server.succeed("vex snapraid-scrub")
        server.succeed("vex snapraid-status >&2")
        server.succeed("systemctl cat snapraid-sync.timer snapraid-scrub.timer")

    with subtest("a dead disk takes the pool away, and nothing is written in its place"):
        server.succeed("systemctl stop storage.mount mnt-disk2.mount")
        server.succeed(f"wipefs -a {b} && udevadm trigger && udevadm settle")
        server.fail("timeout 200 systemctl start storage.mount")
        server.fail("timeout 200 systemctl start snapraid-sync.service")
        server.fail("mountpoint -q /storage")
        assert server.succeed("ls -A /mnt/disk2").strip() == ""

    with subtest("replace it and restore its files"):
        server.succeed(f"echo y | vex disk-wipe {d}")
        server.succeed(f"vexctl mergerfs replace disk2 {d}")
        set_uuid(d, 2)
        server.succeed("systemctl reset-failed; systemctl start storage.mount")
        # SnapRAID does not take the empty disk for a disk whose files were deleted.
        server.fail("systemctl start snapraid-sync.service")
        server.succeed("vex snapraid-recover disk2 >&2")
        server.succeed("grep -x two /storage/second")
        server.fail("test -e /var/lib/vexos/snapraid-recovering")
        # An unfinished recovery keeps the syncs off.
        server.succeed("mkdir -p /var/lib/vexos && echo disk2 > /var/lib/vexos/snapraid-recovering")
        server.succeed("journalctl --rotate && journalctl --vacuum-time=1s")
        server.fail("systemctl start snapraid-sync.service")
        server.wait_until_succeeds(
            "journalctl -u 'notify-failure@*' | grep 'Notify that snapraid-sync'", timeout=60
        )
        server.succeed("journalctl -u snapraid-sync | grep snapraid-recover-done")
        server.succeed("vexctl mergerfs recover-done")
        server.succeed("systemctl reset-failed; vex snapraid-sync")

    with subtest("a new parity disk"):
        server.succeed("systemctl stop storage.mount mnt-parity1.mount")
        server.succeed(f"wipefs -a {c}")
        server.succeed(f"vexctl mergerfs replace parity1 {c}")
        set_uuid(c, 3)
        server.succeed("systemctl reset-failed; systemctl start storage.mount mnt-parity1.mount")
        server.succeed("echo y | vex snapraid-rebuild-parity >&2")
        server.succeed("test -s /mnt/parity1/snapraid.parity")
        server.succeed("vex snapraid-sync")

    with subtest("remove a disk: it leaves the parity and keeps its files"):
        server.succeed("echo more > /mnt/disk1/third && vex snapraid-sync")
        server.succeed("rm /mnt/disk1/third")
        server.fail("vexctl mergerfs remove disk2 >&2")
        server.succeed("systemctl is-active snapraid-sync.timer")
        server.succeed("vex snapraid-sync")
        server.succeed("vexctl mergerfs remove disk2 >&2")
        switch("removed")
        server.succeed("systemctl is-active snapraid-sync.timer")
        server.succeed("grep -x one /storage/first")
        server.fail("test -e /storage/second")
        server.succeed("vex snapraid-sync")
        server.succeed("vex snapraid-status >&2")
        server.succeed(f"mount {d} /mnt && grep -x two /mnt/second && umount /mnt")

    with subtest("parity disks come and go"):
        server.succeed(f"vexctl mergerfs add {b} --parity")
        set_uuid(b, 4)
        switch("double")
        # A new parity level is written by a full sync only.
        server.fail("systemctl start snapraid-sync.service")
        server.succeed("systemctl reset-failed; echo y | vex snapraid-rebuild-parity >&2")
        server.succeed("test -s /mnt/parity2/snapraid.2-parity")
        server.succeed("vexctl mergerfs remove parity2")
        switch("removed")
        server.succeed("vex snapraid-sync")
        server.succeed("vexctl mergerfs remove parity1")
        switch("one")
        server.fail("test -e /etc/snapraid.conf")
        server.succeed(f"wipefs -a {c}")
        server.succeed(f"vexctl mergerfs add {c} --parity")
        set_uuid(c, 3)
        switch("removed")
        server.succeed("vex snapraid-sync")
        server.succeed("test -s /mnt/parity1/snapraid.parity")

    with subtest("boot with the disks gone"):
        degraded.wait_for_unit("multi-user.target", timeout=600)
        degraded.fail("mountpoint -q /storage")
        degraded.fail("systemctl is-active emergency.target")
        degraded.fail("timeout 200 systemctl start snapraid-sync.service")
        degraded.fail("test -e /mnt/parity1/snapraid.parity")
  '';
}
