# Dockhand, a web interface for the Podman containers
# (docs/adr/0017-service-catalog.md). It holds the root Podman socket.
# tests/vm/services.nix runs it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  port = 8073;
  # One path inside and outside the container, so that the compose files
  # Dockhand keeps there may bind directories next to them.
  dataDir = "/var/lib/dockhand";
  image = import ./container.nix { inherit pkgs; } {
    name = "docker.io/fnsys/dockhand";
    tag = "v1.0.62";
    digest = "sha256:ec63e06a52b4050c239f21a7d2206d4eb126a51193d71b5d68a8d69cbf83371f";
    hash = "sha256-TswERjb0D3hJM16tu9i8x20K8G3OqqGvWJFtE7B+Xd8=";
  };
in
{
  config = lib.mkIf config.vexos.services.dockhand.enable {
    programs.vexosBackup.services.dockhand = {
      paths = [ dataDir ];
      units = [ "podman-dockhand.service" ];
      required = [ "${dataDir}/db/dockhand.db" ];
    };

    virtualisation.oci-containers.containers.dockhand = image // {
      environment = {
        PORT = toString port;
        DATA_DIR = dataDir;
      };
      volumes = [
        "/run/podman/podman.sock:/var/run/docker.sock"
        "${dataDir}:${dataDir}"
      ];
    };

    systemd.services.podman-dockhand = {
      requires = [ "podman.socket" ];
      after = [ "podman.socket" ];
    };

    systemd.tmpfiles.rules = [ "d ${dataDir} 0700 root root -" ];

    networking.firewall.allowedTCPPorts = [ port ];
  };
}
