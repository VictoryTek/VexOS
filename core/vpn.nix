# The PIA VPN feature (docs/adr/0037-vpn.md): a tunnel service over whatever
# link NetworkManager has up, and an nftables kill switch. The desktop app is
# installed where there is a display. tests/vm/vpn.nix runs it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.vexos.vpn;
  vpn = pkgs.callPackage ../pkgs/vexos-vpn { };
  user = config.vexos.user.name;
  always = cfg.killSwitch.mode == "always";

  # The same values as pkgs/vexos-vpn/vexos-vpn.sh.
  fwmark = "0x5650";
  table = "22096";

  tunnels = ''{ "pia0", "pia0-ovpn", "tailscale0" }'';

  # The local network, but never its DNS: the router must not resolve public
  # names for this machine.
  lanRules = lib.optionalString cfg.killSwitch.allowLan ''
    ip daddr @lan udp dport { 53, 853 } drop
    ip daddr @lan tcp dport { 53, 853 } drop
    ip daddr @lan accept
  '';

  # Tailnet addresses leave through Tailscale or not at all: while it shuts down,
  # its routes go before its address does, and a reply would take the network card.
  tailnetRule = ''oifname != "tailscale0" ip daddr 100.64.0.0/10 drop'';

  # One transaction, so a reload has no moment without rules. Only `ct direction
  # reply` passes on connection state: this machine answers who connected to it,
  # while its own connections stay in the tunnel even once established.
  ruleset = pkgs.writeText "vexos-killswitch.nft" ''
    table inet vexos_killswitch
    delete table inet vexos_killswitch
    table inet vexos_killswitch {
      # PIA's server addresses, filled from the cached server list by
      # `vexos-vpn killswitch sync`.
      set pia_servers { type ipv4_addr; }
      # Short-lived entries for fetching the first server list.
      set bootstrap { type ipv4_addr; flags timeout; }
      set lan {
        type ipv4_addr; flags interval;
        elements = { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 224.0.0.0/4, 255.255.255.255 }
      }

      chain output {
        type filter hook output priority filter; policy drop;

        oifname "lo" accept
        # Refused, not dropped, so a program moves on to IPv4 at once.
        meta nfproto ipv6 reject with icmpx admin-prohibited
        # A lease server may sit in the tailnet's address range.
        udp sport 68 udp dport 67 accept
        ${tailnetRule}
        ct direction reply accept
        oifname ${tunnels} accept
        # Containers and virtual machines on this machine.
        oifname "podman*" accept
        oifname "virbr*" accept

        meta mark ${fwmark} ip daddr @pia_servers accept
        meta skuid 0 ip daddr @pia_servers tcp dport { 443, 1337 } accept
        meta skuid 0 ip daddr @bootstrap udp dport 53 accept
        meta skuid 0 ip daddr @bootstrap tcp dport { 53, 443 } accept
        ${lanRules}
      }

      # Containers and virtual machines behind this one.
      chain forward {
        type filter hook forward priority filter; policy drop;

        meta nfproto ipv6 drop
        ${tailnetRule}
        ct direction reply accept
        oifname ${tunnels} accept
        oifname "podman*" accept
        oifname "virbr*" accept
        ${lanRules}
      }
    }
  '';

  killswitchStart = pkgs.writeShellScript "vexos-killswitch-start" ''
    set -eu
    ${pkgs.nftables}/bin/nft -f ${ruleset}
    # Tailscale marks its own packets 0x80000 and routes them past every other
    # table. Send them into the tunnel; with the tunnel down that table is empty
    # and the kill switch drops them.
    ${pkgs.iproute2}/bin/ip -4 rule del pref 5200 2>/dev/null || true
    ${pkgs.iproute2}/bin/ip -4 rule add pref 5200 fwmark 0x80000/0xff0000 table ${table}
    ${vpn}/bin/vexos-vpn killswitch sync || true
  '';

  killswitchStop = pkgs.writeShellScript "vexos-killswitch-stop" ''
    ${pkgs.iproute2}/bin/ip -4 rule del pref 5200 2>/dev/null || true
    ${pkgs.nftables}/bin/nft delete table inet vexos_killswitch 2>/dev/null || true
  '';

  setter = what: {
    description = "Set the VPN ${what} to %i";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${vpn}/bin/vexos-vpn ${what} %i";
    };
  };
in
{
  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        environment.systemPackages = [ vpn ];
        programs.vex-vpn.enable = config.vexos.display;
        programs.vex.fragments = [ ./vpn.just ];

        environment.etc."vexos-vpn/config".text = ''
          DEFAULT_REGION=${lib.escapeShellArg cfg.region}
          DEFAULT_PROTOCOL=${lib.escapeShellArg cfg.protocol}
          CREDENTIALS_FILE=${lib.escapeShellArg cfg.credentialsFile}
          KILLSWITCH_MODE=${lib.escapeShellArg cfg.killSwitch.mode}
          AUTOCONNECT=${lib.boolToString cfg.autoConnect}
        '';

        # The tunnel server's replies arrive on the network card while the route
        # back to it leads into the tunnel, which strict filtering drops.
        networking.firewall.checkReversePath = "loose";

        systemd.services.vexos-vpn = {
          description = "PIA VPN tunnel";
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
            "systemd-resolved.service"
            "vexos-killswitch.service"
          ];
          wantedBy = lib.optional cfg.autoConnect "multi-user.target";
          # Retries for as long as it is meant to be up: no network joined yet,
          # or PIA unreachable.
          unitConfig.StartLimitIntervalSec = 0;
          # The daemon reads its settings once.
          restartTriggers = [ config.environment.etc."vexos-vpn/config".source ];
          serviceConfig = {
            ExecStart = "${vpn}/bin/vexos-vpn daemon";
            ExecStopPost = "${vpn}/bin/vexos-vpn teardown";
            Restart = "always";
            RestartSec = 10;
            # World-readable for `vexos-vpn status`; the credentials and the
            # token in it are root's alone.
            StateDirectory = "vexos-vpn";
            StateDirectoryMode = "0755";
            RuntimeDirectory = "vexos-vpn";
            RuntimeDirectoryMode = "0755";
            RuntimeDirectoryPreserve = "restart";
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
          };
        };

        # How the primary user, and the app, change region and protocol.
        systemd.services."vexos-vpn-region@" = setter "region";
        systemd.services."vexos-vpn-protocol@" = setter "protocol";

        security.polkit.extraConfig = ''
          // VexOS VPN: the primary user drives the tunnel without sudo.
          polkit.addRule(function(action, subject) {
            if (action.id !== "org.freedesktop.systemd1.manage-units" || subject.user !== "${user}") {
              return polkit.Result.NOT_HANDLED;
            }
            var unit = action.lookup("unit");
            var verb = action.lookup("verb");
            if (unit === "vexos-vpn.service" &&
                (verb === "start" || verb === "stop" || verb === "restart")) {
              return polkit.Result.YES;
            }
            if (verb === "start" &&
                /^vexos-vpn-(region@[a-z0-9_-]+|protocol@(wireguard|openvpn))\.service$/.test(unit)) {
              return polkit.Result.YES;
            }
            if (unit === "vexos-killswitch.service") {
              if (verb === "start") { return polkit.Result.YES; }
              if (verb === "stop") { return polkit.Result.${if always then "AUTH_ADMIN" else "YES"}; }
            }
            return polkit.Result.NOT_HANDLED;
          });
        '';
      }

      (lib.mkIf (cfg.killSwitch.mode != "off") {
        systemd.services.vexos-killswitch = {
          description = "VPN kill switch: only the tunnel reaches the internet";
          before = [ "network-pre.target" ];
          wants = [ "network-pre.target" ];
          wantedBy = lib.optional always "multi-user.target";
          # A rebuild swaps the rules in place instead of stopping and starting.
          reloadIfChanged = true;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = killswitchStart;
            ExecReload = killswitchStart;
            ExecStop = killswitchStop;
          };
        };
      })

      (lib.mkIf always {
        # Without the rules NetworkManager does not start, so the machine never
        # comes up online unprotected. Not Requires=: that would also stop
        # NetworkManager whenever the kill switch is turned off.
        systemd.services.NetworkManager = {
          wants = [ "vexos-killswitch.service" ];
          after = [ "vexos-killswitch.service" ];
          serviceConfig.ExecStartPre = [ "${pkgs.nftables}/bin/nft list table inet vexos_killswitch" ];
        };
      })
    ]
  );
}
