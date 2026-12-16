{
  inputs.vexos.url = "github:VictoryTek/VexOS";

  outputs =
    { vexos, ... }:
    {
      nixosConfigurations.vexos = vexos.lib.mkVexosSystem { hostDir = ./.; };
    };
}
