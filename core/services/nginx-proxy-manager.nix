# Nginx Proxy Manager, a reverse proxy with a web interface
# (docs/adr/0017-service-catalog.md). tests/vm/services.nix runs it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  dataDir = "/var/lib/nginx-proxy-manager";
  image = import ./container.nix { inherit pkgs; } {
    name = "docker.io/jc21/nginx-proxy-manager";
    tag = "2.17.1";
    digest = "sha256:d2af7b6fd844a03d20a4db93d0ec78391d66a87d71682ea84865bbb2493ad7de";
    hash = "sha256-hhhaaPJZjQErq9hK4WcbdCLgPUG0yPZPlwFpjDqOI6k=";
  };
in
{
  config = lib.mkIf config.vexos.services.nginx-proxy-manager.enable {
    programs.vexosBackup.services.nginx-proxy-manager = {
      paths = [ dataDir ];
      units = [ "podman-nginx-proxy-manager.service" ];
      required = [ "${dataDir}/data/database.sqlite" ];
    };

    # No INITIAL_ADMIN_PASSWORD: it would sit in the world-readable Nix store.
    virtualisation.oci-containers.containers.nginx-proxy-manager = image // {
      volumes = [
        "${dataDir}/data:/data"
        "${dataDir}/letsencrypt:/etc/letsencrypt"
      ];
    };

    # The data holds the certificates' private keys.
    systemd.tmpfiles.rules = [
      "d ${dataDir} 0700 root root -"
      "d ${dataDir}/data 0700 root root -"
      "d ${dataDir}/letsencrypt 0700 root root -"
    ];

    # HTTP, HTTPS and the web interface. The backend's port 3000 stays closed.
    networking.firewall.allowedTCPPorts = [
      80
      81
      443
    ];
  };
}
