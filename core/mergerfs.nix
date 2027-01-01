# A mergerfs pool at /storage with optional SnapRAID parity
# (docs/adr/0031-mergerfs-snapraid.md). Inert while no disk is listed.
# tests/vm/mergerfs.nix runs it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.vexos.storage.mergerfs;
  inherit (cfg) disks parity;
  all = disks ++ parity;

  mountPoint = disk: "/mnt/${disk.name}";
  names = map (d: d.name) all;
  uuids = map (d: d.uuid) all;

  # SnapRAID keeps its name for a data disk in the parity: d2 is disk2.
  dataName = disk: "d${lib.removePrefix "disk" disk.name}";
  parityLevel = disk: lib.toInt (lib.removePrefix "parity" disk.name);
  parityFile =
    disk:
    let
      level = parityLevel disk;
    in
    "${mountPoint disk}/snapraid.${lib.optionalString (level > 1) "${toString level}-"}parity";

  # A unit that fails, unlike one refused by an assertion, is notified about.
  checkRecovered = pkgs.writeShellScript "snapraid-check-recovered" ''
    if [ -e /var/lib/vexos/snapraid-recovering ]; then
      echo "A recovery is not finished: run vex snapraid-recover again, or give up the files still missing with vex snapraid-recover-done." >&2
      exit 1
    fi
  '';

  # A sync with a disk missing would write to the system disk in its place, and
  # one during an unfinished recovery would drop the files not yet restored from
  # the parity. `vexctl mergerfs recover` makes the marker.
  snapraidUnit = {
    unitConfig.RequiresMountsFor = map mountPoint all;
    serviceConfig.ExecStartPre = [ "${checkRecovered}" ];
    onFailure = [ "notify-failure@%n.service" ];
  };
in
{
  config = lib.mkMerge [
    {
      programs.vex.fragments = [
        ./disks.just
        ./mergerfs-add.just
      ];
    }
    (lib.mkIf (all != [ ]) {
      assertions = [
        {
          assertion = disks != [ ];
          message = "vexos.storage.mergerfs.parity protects the pool's disks, and storage.mergerfs.disks lists none.";
        }
        {
          assertion = lib.allUnique names && lib.allUnique uuids;
          message = "Two disks of vexos.storage.mergerfs have the same name or uuid.";
        }
        {
          assertion = lib.all (d: parityLevel d <= lib.length parity) parity;
          message = "vexos.storage.mergerfs.parity is named parity1, parity2 and so on, without gaps.";
        }
      ];

      system.fsPackages = [ pkgs.mergerfs ];
      environment.systemPackages = [ pkgs.mergerfs ];

      fileSystems =
        lib.listToAttrs (
          map (d: {
            name = mountPoint d;
            value = {
              device = "/dev/disk/by-uuid/${d.uuid}";
              inherit (d) fsType;
              # A dead disk must not stop the boot.
              options = [ "nofail" ];
            };
          }) all
        )
        // lib.optionalAttrs (disks != [ ]) {
          "/storage" = {
            device = lib.concatMapStringsSep ":" mountPoint disks;
            fsType = "fuse.mergerfs";
            options = [
              "nofail"
              "category.create=mfs"
              "moveonenospc=true"
              "minfreespace=${cfg.minFreeSpace}"
              "cache.files=partial"
              "dropcacheonclose=true"
              # Both are what an NFS export of the pool needs.
              "never-forget-nodes=true"
              "inodecalc=path-hash"
              "fsname=mergerfs"
            ]
            # Without all its disks the pool is not mounted: a new file would go
            # to the system disk, and hide there once the disk is back.
            ++ map (d: "x-systemd.requires-mounts-for=${mountPoint d}") disks;
          };
        };

      programs.vex.fragments = [ ./mergerfs.just ];
    })
    (lib.mkIf (parity != [ ] && disks != [ ]) {
      services.snapraid = {
        enable = true;
        dataDisks = lib.listToAttrs (
          map (d: {
            name = dataName d;
            value = "${mountPoint d}/";
          }) disks
        );
        parityFiles = map parityFile (lib.sortOn parityLevel parity);
        # Every disk holds a copy of the file list. SnapRAID reads the first it
        # finds: a parity disk's is current, where a pool disk that left and came
        # back may bring an old one.
        contentFiles = map (d: "${mountPoint d}/snapraid.content") (parity ++ disks);
        exclude = [ "/lost+found/" ];
        # `snapraid touch` fails before the first sync, which would never run.
        touchBeforeSync = false;
        sync.interval = lib.mkDefault "daily";
        scrub.interval = lib.mkDefault "weekly";
      };

      systemd.services.snapraid-sync = snapraidUnit;
      systemd.services.snapraid-scrub = snapraidUnit;

      programs.vex.fragments = [ ./snapraid.just ];
    })
  ];
}
