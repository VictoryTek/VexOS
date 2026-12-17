{
  inputs.vexos.url = "github:VictoryTek/VexOS/v0.1.0";

  outputs =
    { vexos, ... }:
    {
      nixosConfigurations.vexos = vexos.lib.mkVexosSystem { hostDir = ./.; };
    };
}
