# A service starts only once the disks its data is on are mounted: without
# this, one that did not mount leaves an empty directory the service fills with
# new data (docs/adr/0017-service-catalog.md).
{ config, lib, ... }:
{
  systemd.services = lib.mkMerge (
    map (
      service:
      lib.listToAttrs (
        map (unit: {
          name = lib.removeSuffix ".service" unit;
          value.unitConfig.RequiresMountsFor = service.paths;
        }) service.units
      )
    ) (lib.attrValues config.programs.vexosBackup.services)
  );
}
