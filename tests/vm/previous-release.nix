# The last release, as the upgrade tests start from it: its source
# (previous-release.json, checked by scripts/ci/check-release.sh) and its lib,
# given this checkout's inputs. Each release takes the ones it declares, so the
# pin can move past a release that added one.
inputs:
let
  pin = builtins.fromJSON (builtins.readFile ./previous-release.json);
  source = builtins.fetchTree {
    type = "github";
    owner = "VictoryTek";
    repo = "VexOS";
    inherit (pin) rev narHash;
  };
  lib = import "${source}/lib";
in
{
  inherit pin source;
  lib = lib (builtins.intersectAttrs (builtins.functionArgs lib) inputs);
}
