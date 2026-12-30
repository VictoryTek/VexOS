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
          post() { curl -sf -X POST -H "X-Title: $title" "$@" --data-raw "$message" ${lib.escapeShellArg cfg.ntfyUrl} >/dev/null 2>&1 || true; }
          ${
            if cfg.tokenFile == null then
              "post"
            else
              ''
                # The header goes in on stdin, not the command line, so ps never shows the token.
                if token=$(cat ${lib.escapeShellArg cfg.tokenFile} 2>/dev/null); then
                  printf 'Authorization: Bearer %s\n' "$token" | post -H @-
                else
                  post
                fi''
          }
        '';
  };
in
{
  # Nothing reads the token path while notifications are off; this does, so the
  # option's type refuses a bad one there too.
  assertions = [
    {
      assertion = cfg.tokenFile != "";
      message = "vexos.notify.tokenFile is null or a path.";
    }
  ];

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
