# ntfy, a server for push notifications (docs/adr/0017-service-catalog.md).
# tests/vm/services.nix runs it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  port = 2586;
  stateDir = "/var/lib/private/ntfy-sh";

  # Before the first start there is no account, and with everything denied by
  # default nobody could publish or subscribe. The password is made on the
  # machine, so it is in no store path. The database is put in place last, so a
  # start that failed half way is repeated.
  seed = pkgs.writeShellScript "ntfy-seed" ''
    set -euo pipefail
    umask 077
    cd "$STATE_DIRECTORY"
    [ ! -e auth.db ] || exit 0
    password=$(${pkgs.coreutils}/bin/head -c 18 /dev/urandom | ${pkgs.coreutils}/bin/base64 | ${pkgs.coreutils}/bin/tr '+/' '-_')
    printf '%s\n' "$password" > initial-password
    ${pkgs.coreutils}/bin/rm -f auth.db.seed
    # ntfy adds users to a file that exists only.
    : > auth.db.seed
    NTFY_PASSWORD=$password ${lib.getExe' config.services.ntfy-sh.package "ntfy"} user --auth-file="$PWD/auth.db.seed" add --role=admin admin
    ${pkgs.coreutils}/bin/mv auth.db.seed auth.db
  '';
in
{
  config = lib.mkIf config.vexos.services.ntfy.enable {
    programs.vexosBackup.services.ntfy = {
      paths = [ stateDir ];
      units = [ "ntfy-sh.service" ];
      required = [ "${stateDir}/auth.db" ];
      reown = true;
    };

    # The database names are those of vexos-nix, so its data is taken over.
    services.ntfy-sh = {
      enable = true;
      settings = {
        # The module wants one. Links in messages would start with it, and a
        # server without a display does not announce this name on the network,
        # so no attachments are taken.
        base-url = lib.mkDefault "http://${config.networking.hostName}.local:${toString port}";
        listen-http = ":${toString port}";
        attachment-cache-dir = "";
        auth-file = "/var/lib/ntfy-sh/auth.db";
        cache-file = "/var/lib/ntfy-sh/cache.db";
        auth-default-access = "deny-all";
        enable-login = true;
      };
    };

    systemd.services.ntfy-sh.serviceConfig.ExecStartPre = "${seed}";

    networking.firewall.allowedTCPPorts = [ port ];
  };
}
