# 0038. DNS resolver and ad blocking

Status: accepted

## Context

vexos-nix offers Unbound, AdGuard Home and Pi-hole (`docs/parity.md` §8). [ADR 0017](0017-service-catalog.md) makes each a `vexos.services.<name>.enable`, off by default, and an enabled service opens its port to the LAN. A DNS server that answers anyone is used to flood others with answers, and systemd-resolved holds port 53 on loopback.

## Decision

- Unbound is `vexos.services.unbound.enable`: the NixOS module, recursive and validating DNSSEC, on port 5335 (TCP and UDP), the port vexos-nix used. It is the upstream for an ad blocker, and port 53 stays free for one.
- AdGuard Home is `vexos.services.adguard.enable`: the NixOS module, DNS on port 53 (TCP and UDP), web interface on 3080 because Nginx Proxy Manager holds 3000. Its upstream is Unbound when that is enabled, otherwise Quad9 over HTTPS.
- Pi-hole is `vexos.services.pihole.enable`: the NixOS modules `pihole-ftl` and `pihole-web`, DNS on port 53, web interface on 8053, its password made on the machine, Steven Black's list, fetched again every week. Upstream as for AdGuard Home. Its settings are read-only in the interface; its NTP server and time sync are off.
- AdGuard Home and Pi-hole are refused together: both serve port 53 (`lib/schema.nix` and `core/services/pihole.nix`).
- Pi-hole has no list of allowed clients, so it listens everywhere and the firewall opens port 53 to the private ranges only.
- Without a user AdGuard Home has no login, and anyone on the LAN could redirect every name. The first start makes an `admin` password on the machine, in a file only root reads, and adds the AdGuard DNS filter list. Both stay the user's to change in `AdGuardHome.yaml` and the web interface. The ports, the upstream and the allowed clients are applied over that file at every start.
- While an ad blocker is enabled, systemd-resolved does not listen on port 53, and `/etc/resolv.conf` names the network's DNS servers (`core/services/dns-port.nix`). The DNS of container networks moves to port 5453, where netavark redirects the containers.
- A DNS service answers this machine, private and link-local addresses and Tailscale's range (`core/services/private-ranges.nix`), and refuses the rest. A client with a public IPv6 address of the home network is refused.
- Enabling a DNS service does not change which resolver this machine uses.

[DNS and ad blocking](../dns.md) lists the ports, the supported combinations and the conflicts.

## Consequences

- Unbound asks the name servers directly, so nothing forwards through a provider, and it needs outbound port 53. While the VPN ([ADR 0037](0037-vpn.md)) is connected those queries leave through the tunnel.
- Programs that listen on port 53 of one address, such as the DNS of libvirt's default network, cannot start beside an ad blocker, which holds it on every address. Containers running when the blocker is enabled or disabled keep the old DNS port until a reboot.
- Programs that read `/etc/resolv.conf` instead of asking resolved lose its per-connection routing while a blocker is enabled.
- The web interface cannot change the password; `docs/dns.md` says how.
- Backups hold `/var/lib/unbound`, which is only the DNSSEC root key: every service registers its data ([ADR 0029](0029-restic-backups.md)).

## Enforced by

`vm-services` turns Unbound and AdGuard Home on and off on a running server: default off, a query answered for another machine on the LAN and refused for a public address, no listener once disabled, and a port already taken keeps the service from starting. For AdGuard Home it also logs in with the generated password, blocks a name and asks through Unbound. For Pi-hole it checks the same with a local block list, and that the weekly refresh does not start while Pi-hole is stopped; a taken port is not tested, and Pi-hole keeps running without the listener that failed. `tests/schema-invalid/two-ad-blockers.json` covers the refusal. The VM runs without the internet, so recursion, Quad9 and the downloaded lists are not tested.
