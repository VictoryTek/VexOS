# VPN recipes (docs/adr/0037-vpn.md), on a machine with `vpn.enable` on.

# Store your PIA username and password, readable by root only.
[group('VPN')]
vpn-login:
    sudo vexos-vpn login

# Check that PIA accepts the stored login.
[group('VPN')]
vpn-selftest:
    sudo vexos-vpn selftest

# Connect the VPN.
[group('VPN')]
vpn-up:
    vexos-vpn up

# Disconnect the VPN. With the kill switch on, this leaves you offline.
[group('VPN')]
vpn-down:
    vexos-vpn down

# Show the VPN and kill switch state.
[group('VPN')]
vpn-status:
    vexos-vpn status

# List PIA regions.
[group('VPN')]
vpn-regions:
    vexos-vpn regions

# Choose a region, or auto for the fastest.
[group('VPN')]
[arg('region', pattern='[a-z0-9][a-z0-9_-]*')]
vpn-region region:
    vexos-vpn region {{ quote(region) }}

# Switch protocol: wireguard or openvpn.
[group('VPN')]
[arg('protocol', pattern='wireguard|openvpn')]
vpn-protocol protocol:
    vexos-vpn protocol {{ quote(protocol) }}

# Block all internet traffic outside the tunnel.
[group('VPN')]
kill-switch-on:
    vexos-vpn killswitch on

# Restore normal internet access.
[group('VPN')]
kill-switch-off:
    vexos-vpn killswitch off
