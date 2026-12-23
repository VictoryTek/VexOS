# Event notifications through ntfy. `vexos-notify <message> [title]` posts to
# the topic in vexos.notify.ntfyUrl and does nothing when it is unset;
# `notify-failure@<unit>` is the OnFailure target that reports a failed unit;
# a unit opts in with `onFailure = [ "notify-failure@%n.service" ]` (nix-gc does).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.vexos.notify;

  notify = pkgs.writeShellApplication {
    name = "vexos-notify";
    runtimeInputs = [ pkgs.curl ];
    text =
      if cfg.ntfyUrl == null then
        "exit 0"
      else
        ''
          message="''${1:-}"
          title="''${2:-VexOS}"
          auth=()
          ${lib.optionalString (cfg.tokenFile != null) ''
            if token=$(cat ${lib.escapeShellArg cfg.tokenFile} 2>/dev/null); then
              # The header goes through a pipe, not the command line, so ps never shows the token.
              auth=(-H @<(printf 'Authorization: Bearer %s\n' "$token"))
            fi
          ''}
          curl -sf -X POST -H "X-Title: $title" "''${auth[@]}" -d "$message" ${lib.escapeShellArg cfg.ntfyUrl} >/dev/null 2>&1 || true
        '';
  };
in
{
  environment.systemPackages = [ notify ];

  # Notification is best effort: a down server never fails the unit.
  systemd.services."notify-failure@" = {
    description = "Notify that %i failed";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = ''${notify}/bin/vexos-notify "%i failed on %H"'';
    };
  };
}
