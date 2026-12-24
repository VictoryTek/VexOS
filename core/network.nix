# Networking every role keeps (docs/adr/0022-network-settings.md): NetworkManager,
# systemd-resolved, Avahi, the firewall and Tailscale. SSH is in security.nix.
# tests/vm/desktop.nix asserts the services on a running system.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.vexos;
  static = cfg.network.staticWired;
in
{
  networking = {
    hostName = cfg.hostName;
    networkmanager = {
      enable = true;
      # A wired profile with no interface name: a kernel renaming the interface
      # (eno1 to enp3s0) does not lose it. The static one outranks the fallback.
      ensureProfiles.profiles = {
        wired-fallback = {
          connection = {
            id = "Wired Fallback";
            type = "ethernet";
            autoconnect = "true";
            autoconnect-priority = "-999";
          };
          ipv4.method = "auto";
          ipv6 = {
            method = "auto";
            addr-gen-mode = "stable-privacy";
          };
        };
      }
      // lib.optionalAttrs (static != null) {
        wired-static = {
          connection = {
            id = "Wired Static";
            type = "ethernet";
            autoconnect = "true";
            autoconnect-priority = "10";
          };
          ipv4 = {
            method = "manual";
            address1 = "${static.address},${static.gateway}";
            dns = lib.concatMapStrings (d: "${d};") static.dns;
          };
          ipv6 = {
            method = "auto";
            addr-gen-mode = "stable-privacy";
          };
        };
      };
    };
    firewall.enable = true;
  };

  services.resolved = {
    enable = true;
    # Avahi answers mDNS; resolved answering it too splits the multicast traffic.
    settings.Resolve = {
      DNSSEC = "allow-downgrade";
      FallbackDNS = "1.1.1.1 9.9.9.9";
      MulticastDNS = "no";
      LLMNR = "no";
    };
  };

  services.avahi = {
    enable = true;
    nssmdns4 = true;
    openFirewall = true;
    # mDNS is link-local: on the tunnel it only splits Avahi's attention away
    # from the LAN, where the NAS announcements arrive.
    settings.server.deny-interfaces = [ "tailscale0" ];
  };

  services.tailscale = {
    enable = cfg.tailscale.enable;
    openFirewall = true;
    # A subnet another node advertises that overlaps the LAN would route all LAN
    # traffic into the tunnel.
    extraSetFlags = [ "--accept-routes=false" ];
  };
  systemd.services.tailscaled.serviceConfig.Restart = "on-failure";

  # A rebuild that changes the wired setting takes effect now: drop a stale static
  # profile when none is declared, then bring the declared one up. A boot
  # without a static address, and a rebuild that leaves the wired setting alone,
  # keep the active connection.
  systemd.services.NetworkManager-ensure-profiles.serviceConfig = {
    ExecStartPre = lib.optional (
      static == null
    ) "${pkgs.coreutils}/bin/rm -f /run/NetworkManager/system-connections/wired-static.nmconnection";
    ExecStartPost = pkgs.writeShellScript "vexos-wired-profile-up" ''
      stamp=/run/vexos-wired-profile
      new=${builtins.hashString "sha256" (builtins.toJSON static)}
      old=$(cat "$stamp" 2>/dev/null || true)
      echo "$new" > "$stamp"
      if [ "$old" != "$new" ] && { [ -n "$old" ] || ${if static == null then "false" else "true"}; }; then
        ${config.networking.networkmanager.package}/bin/nmcli --wait 15 connection up id '${
          if static == null then "Wired Fallback" else "Wired Static"
        }' || true
      fi
    '';
  };

  programs.vex.fragments = [ ./network.just ] ++ lib.optional cfg.tailscale.enable ./tailscale.just;
}
