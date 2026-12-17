{
  inputs.vexos.url = "github:VictoryTek/VexOS/v0.0.9";

  outputs =
    { vexos, ... }:
    {
      nixosConfigurations.vexos = vexos.lib.mkVexosSystem { hostDir = ./.; };
    };
}
