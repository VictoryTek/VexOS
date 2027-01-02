# 0038. DNS resolver and ad blocking

Status: accepted

## Context

vexos-nix offers Unbound, AdGuard Home and Pi-hole (`docs/parity.md` §8). [ADR 0017](0017-service-catalog.md) makes each a `vexos.services.<name>.enable`, off by default, and an enabled service opens its port to the LAN. A DNS server that answers anyone is used to flood others with answers, and systemd-resolved holds port 53 on loopback.

## Decision

- Unbound is `vexos.services.unbound.enable`: the NixOS module, recursive and validating DNSSEC, on port 5335 (TCP and UDP), the port vexos-nix used. It is the upstream for an ad blocker, and port 53 stays free for one.
- A DNS service answers this machine, private and link-local addresses and Tailscale's range (`core/services/private-ranges.nix`), and refuses the rest. A client with a public IPv6 address of the home network is refused.
- Enabling a DNS service does not change which resolver this machine uses.

[DNS and ad blocking](../dns.md) lists the ports, the supported combinations and the conflicts.

## Consequences

- Unbound asks the name servers directly, so nothing forwards through a provider, and it needs outbound port 53. While the VPN ([ADR 0037](0037-vpn.md)) is connected those queries leave through the tunnel.
- Backups hold `/var/lib/unbound`, which is only the DNSSEC root key: every service registers its data ([ADR 0029](0029-restic-backups.md)).

## Enforced by

`vm-services` turns Unbound on and off on a running server: default off, a query answered for another machine on the LAN and refused for a public address, no listener once disabled, and a port already taken keeps it from starting. It runs without the internet, so recursion itself is not tested.
