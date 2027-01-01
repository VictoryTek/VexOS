# A service starts only once the disks its data is on or holds are mounted:
# without this, one that did not mount leaves an empty directory the service
# fills with new data (docs/adr/0017-service-catalog.md).
{ config, lib, ... }:
let
  mounts = map (f: f.mountPoint) (lib.attrValues config.fileSystems);
  # RequiresMountsFor covers the mounts above a path, not those below it.
  below = paths: lib.filter (m: lib.any (p: lib.hasPrefix "${p}/" m) paths) mounts;
in
{
  systemd.services = lib.mkMerge (
    map (
      service:
      lib.listToAttrs (
        map (unit: {
          name = lib.removeSuffix ".service" unit;
          value.unitConfig.RequiresMountsFor = service.paths ++ below service.paths;
        }) service.units
      )
    ) (lib.attrValues config.programs.vexosBackup.services)
  );
}
