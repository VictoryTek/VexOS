# vexos-vpn: the PIA VPN client and the control command of the kill switch
# (docs/adr/0037-vpn.md). core/vpn.nix owns the units, the firewall rules, the
# polkit rule and /etc/vexos-vpn/config; the vex-vpn app calls this command.
#
# It talks to PIA's API (github.com/pia-foss/manual-connections) by IP address,
# with TLS pinned to PIA's CA (ca.rsa.4096.crt, from that repository), so
# connecting needs no DNS and the kill switch can block all of it.
{
  writeShellApplication,
  coreutils,
  curl,
  jq,
  wireguard-tools,
  openvpn,
  iproute2,
  nftables,
  systemd,
  dnsutils,
  gnugrep,
  util-linux,
  gawk,
}:
writeShellApplication {
  name = "vexos-vpn";
  runtimeInputs = [
    coreutils
    curl
    jq
    wireguard-tools
    openvpn
    iproute2
    nftables
    systemd
    dnsutils
    gnugrep
    util-linux
    gawk
  ];
  text = ''
    PIA_CA="${./ca.rsa.4096.crt}"
  ''
  + builtins.readFile ./vexos-vpn.sh;
}
