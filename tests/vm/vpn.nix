# The VPN feature on a headless server against a stand-in for PIA: sign-in,
# connect through the kill switch, tunnel loss, reconnect and turning it off
# (docs/adr/0037-vpn.md). The app is built with the desktop-vpn fixture.
{ pkgs, vexos }:
let
  inherit (pkgs) lib;
  state = (builtins.fromJSON (builtins.readFile ../fixtures/server-headless/vexos.json)) // {
    vpn = {
      enable = true;
      killSwitch.mode = "always";
    };
  };

  # Stands for both the system's certificate authorities and PIA's own.
  certs = pkgs.runCommand "pia-test-certs" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out
    cd $out
    openssl req -x509 -newkey rsa:2048 -nodes -days 36500 -subj "/CN=test CA" \
      -keyout ca.key -out ca.crt
    openssl req -newkey rsa:2048 -nodes -subj "/CN=pia" -keyout server.key -out server.csr
    printf 'subjectAltName=DNS:serverlist.piaservers.net,DNS:meta-test,DNS:wg-test\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n' >ext
    openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 36500 \
      -extfile ext -out server.crt
  '';

  # Sends on one connected socket for the whole test, as a long-lived flow does:
  # it keeps the tunnel's address whatever the routes become.
  sender = pkgs.writeText "sender.py" ''
    import socket
    import time

    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.connect(("203.0.113.10", 9999))
    while True:
        try:
            s.send(b"x")
            s.recv(100, socket.MSG_DONTWAIT)
        except OSError:
            pass
        time.sleep(0.2)
  '';
in
pkgs.testers.runNixOSTest {
  name = "vexos-vpn";

  nodeDefaults = ./role-defaults.nix;

  nodes.internet =
    { pkgs, ... }:
    {
      networking.firewall.enable = false;
      environment.systemPackages = [ pkgs.nftables ];
      networking.interfaces.eth1.ipv4.addresses =
        map
          (address: {
            inherit address;
            prefixLength = 32;
          })
          [
            "1.1.1.1"
            "203.0.113.1"
            "203.0.113.10"
          ];
      # The OpenVPN end: any login, as PIA's takes the token.
      services.openvpn.servers.pia.config = ''
        local 203.0.113.1
        port 8080
        proto udp
        dev tun-pia
        dev-type tun
        topology subnet
        server 10.8.0.0 255.255.255.0
        ca ${certs}/ca.crt
        cert ${certs}/server.crt
        key ${certs}/server.key
        dh none
        auth sha256
        data-ciphers AES-256-GCM
        verify-client-cert none
        username-as-common-name
        script-security 2
        auth-user-pass-verify ${pkgs.coreutils}/bin/true via-env
        explicit-exit-notify 1
      '';
      services.dnsmasq = {
        enable = true;
        resolveLocalQueries = false;
        settings = {
          no-resolv = true;
          bind-dynamic = true;
          address = [
            "/serverlist.piaservers.net/203.0.113.1"
            "/inside.test/198.51.100.7"
          ];
        };
      };
      systemd.services.pia = {
        wantedBy = [ "multi-user.target" ];
        after = [ "network.target" ];
        path = [
          pkgs.wireguard-tools
          pkgs.iproute2
        ];
        preStart = ''
          ip link show wg0 || {
            ip link add wg0 type wireguard
            wg set wg0 listen-port 1337 private-key <(wg genkey)
            ip address add 10.9.0.1/24 dev wg0
            ip address add 10.0.0.242/32 dev wg0
            ip link set wg0 up
          }
        '';
        serviceConfig = {
          ExecStart = "${pkgs.python3}/bin/python3 ${./pia.py} ${certs}/server.crt ${certs}/server.key";
          Restart = "on-failure";
        };
      };
    };

  nodes.machine = {
    imports = vexos.vexosModules {
      hardware = ../stub-hardware.nix;
      inherit state;
    };
    security.pki.certificateFiles = [ "${certs}/ca.crt" ];
    environment.etc."vexos-vpn/config".text = lib.mkAfter "PIA_CA=${certs}/ca.crt\n";
    environment.systemPackages = [
      pkgs.dig
      pkgs.jq
      pkgs.nftables
      pkgs.python3
    ];
    users.users.other.isNormalUser = true;
    specialisation.off.configuration.vexos.vpn.enable = lib.mkOverride 40 false;
    virtualisation.memorySize = 2048;
  };

  testScript =
    { nodes, ... }:
    let
      gateway = nodes.internet.networking.primaryIPAddress;
      gateway6 = nodes.internet.networking.primaryIPv6Address;
      lan = nodes.machine.networking.primaryIPAddress;
    in
    ''
      internet.start()
      internet.wait_for_unit("pia.service")
      internet.wait_for_open_port(80)
      machine.start()
      machine.wait_for_unit("multi-user.target")

      public = "curl -s --max-time 5 http://203.0.113.10/"
      # The internet node's address on the test network, outside any tunnel.
      ping6 = "ping -6 -c1 -W2 ${gateway6}"

      def user(command, name="vex"):
          return machine.succeed(f"su - {name} -c '{command}'")

      def route_to_internet():
          # Only the test network, so the fake internet is the way out.
          machine.succeed("nmcli device set eth0 managed no; ip link set eth0 down")
          machine.succeed("ip route replace default via ${gateway} dev eth1")

      def connected():
          machine.wait_until_succeeds(
              "vexos-vpn status --json | jq -e '.state == \"connected\"'", timeout=120
          )

      route_to_internet()

      with subtest("the kill switch is on at boot: the local network only"):
          machine.succeed("systemctl is-active vexos-killswitch.service")
          machine.fail("systemctl is-active vexos-vpn.service")
          machine.fail(public)
          assert machine.succeed("curl -s --max-time 5 http://${gateway}/") == "${lan}"
          machine.fail("dig +time=2 +tries=1 @${gateway} inside.test")
          machine.fail(ping6)

      with subtest("signing in stores the login for root alone"):
          machine.succeed("printf 'p1234567\\npia-secret\\n' | vexos-vpn login --stdin")
          mode = machine.succeed("stat -c '%U %a' /var/lib/vexos-vpn/credentials")
          assert mode.strip() == "root 400", mode
          user("! cat /var/lib/vexos-vpn/credentials")

      with subtest("the primary user connects through the kill switch"):
          user("vexos-vpn up")
          connected()
          assert machine.succeed(public) == "10.9.0.2"
          machine.succeed("resolvectl query inside.test | grep 198.51.100.7")
          user("! cat /var/lib/vexos-vpn/token")
          assert "pia-secret" not in machine.succeed("journalctl -u vexos-vpn")

      with subtest("no other user drives it, and always mode needs a password"):
          user("! systemctl --no-ask-password stop vexos-vpn.service", "other")
          user("! systemctl --no-ask-password stop vexos-killswitch.service")
          user("vexos-vpn region test")
          connected()

      with subtest("a tunnel whose routes cannot be set up is not connected"):
          user("vexos-vpn down")
          # Adding a rule that exists fails. The daemon deletes one rule of the
          # priority twice before it adds its own, which these two absorb.
          machine.succeed(
              "ip rule add pref 5290 from 192.0.2.1 table main",
              "ip rule add pref 5290 from 192.0.2.2 table main",
              "ip rule add pref 5290 not fwmark 0x5650 table 22096",
          )
          user("vexos-vpn up")
          machine.wait_until_succeeds(
              "journalctl -u vexos-vpn | grep 'could not connect'", timeout=60
          )
          machine.fail("vexos-vpn status --json | jq -e '.state == \"connected\"'")
          # The failed attempt cleared the rules, so the retry succeeds.
          connected()

      with subtest("containers go through the tunnel too"):
          machine.succeed(
              "ip netns add box",
              "ip link add veth0 type veth peer name eth0 netns box",
              "ip address add 10.55.0.1/24 dev veth0 && ip link set veth0 up",
              "ip -n box address add 10.55.0.2/24 dev eth0 && ip -n box link set eth0 up",
              "ip -n box route add default via 10.55.0.1",
              "sysctl -w net.ipv4.ip_forward=1",
              "nft add table ip box",
              "nft add chain ip box nat '{ type nat hook postrouting priority 100; }'",
              "nft add rule ip box nat ip saddr 10.55.0.0/24 masquerade",
          )
          assert machine.succeed(f"ip netns exec box {public}") == "10.9.0.2"

      with subtest("losing the tunnel lets nothing out"):
          # Datagrams that reach the internet node outside the tunnel.
          internet.succeed(
              "nft add table ip outside",
              "nft add chain ip outside pre '{ type filter hook prerouting priority -300; }'",
              "nft add rule ip outside pre iifname eth1 udp dport 9999 counter",
          )

          def outside():
              listing = internet.succeed("nft list table ip outside")
              assert "counter packets 0 " in listing, listing

          internet.succeed("truncate -s0 /run/udp-sources")
          machine.succeed("systemd-run --unit=sender python3 ${sender}")
          internet.wait_until_succeeds("grep -q 10.9.0.2 /run/udp-sources", timeout=30)
          # The route into the tunnel goes first, as when the tunnel is torn
          # down: the flow is established and its address still there.
          machine.succeed("ip rule del pref 5290; sleep 3")
          machine.fail(public)
          machine.fail(f"ip netns exec box {public}")
          outside()
          # A reply to a tailnet address never leaves by the network card.
          machine.succeed("nft list chain inet vexos_killswitch output | grep -F 100.64.0.0/10")
          machine.succeed("ip link del pia0; sleep 3")
          machine.fail(public)
          outside()

      with subtest("the tunnel comes back on its own"):
          connected()
          machine.wait_until_succeeds(f"{public} | grep -x 10.9.0.2", timeout=90)
          machine.succeed("systemctl stop sender")
          outside()

      with subtest("connected without the kill switch, no IPv6 leaves"):
          machine.succeed("systemctl stop vexos-killswitch.service")
          machine.fail(ping6)
          # Refused at once (1), not left to time out (124).
          status, _ = machine.execute(
              "timeout 5 bash -c 'exec 3<>/dev/tcp/${gateway6}/80'"
          )
          assert status == 1, status
          # With the daemon stopped in its tracks, a vanished device still
          # lets nothing out.
          machine.succeed("systemctl kill -s STOP vexos-vpn.service")
          machine.succeed("ip link del pia0")
          machine.fail(public)
          machine.succeed("systemctl kill -s CONT vexos-vpn.service")
          user("vexos-vpn down")
          machine.wait_until_succeeds(ping6, timeout=30)
          machine.succeed("systemctl start vexos-killswitch.service")

      with subtest("OpenVPN connects, and starts over when its server does"):
          user("vexos-vpn protocol openvpn")
          user("vexos-vpn up")
          connected()
          machine.wait_until_succeeds(f"{public} | grep '^10\\.8\\.'", timeout=30)
          internet.succeed("systemctl restart openvpn-pia.service")
          machine.wait_until_succeeds(
              "journalctl -u vexos-vpn | grep 'openvpn exited'", timeout=90
          )
          connected()
          machine.wait_until_succeeds(f"{public} | grep '^10\\.8\\.'", timeout=60)
          user("vexos-vpn protocol wireguard")
          connected()

      with subtest("disconnected, the kill switch still holds"):
          user("vexos-vpn down")
          machine.wait_until_fails("ip link show pia0", timeout=30)
          machine.fail(public)
          machine.fail(f"ip netns exec box {public}")

      with subtest("a rebuild keeps the rules"):
          machine.succeed("/run/booted-system/bin/switch-to-configuration test")
          route_to_internet()
          machine.succeed("systemctl is-active vexos-killswitch.service")
          machine.fail(public)

      with subtest("vex lists the VPN recipes"):
          recipes = machine.succeed("vex --list")
          for name in ["vpn-enable", "vpn-login", "kill-switch-off"]:
              assert name in recipes, recipes

      with subtest("turning it off restores the network"):
          user("vexos-vpn up")
          connected()
          machine.succeed("/run/booted-system/specialisation/off/bin/switch-to-configuration test")
          route_to_internet()
          machine.fail("command -v vexos-vpn")
          machine.fail("ip link show pia0")
          machine.fail("nft list table inet vexos_killswitch")
          machine.fail("nft list table inet vexos_vpn_dns")
          rules = machine.succeed("ip rule")
          assert "22096" not in rules and "suppress_prefixlength" not in rules, rules
          machine.wait_until_succeeds(f"{public} | grep -x ${lan}", timeout=30)
          failed = machine.succeed("systemctl --failed --no-legend")
          assert failed.strip() == "", failed
    '';
}
