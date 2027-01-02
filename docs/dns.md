# DNS and ad blocking

The DNS services are off until enabled ([ADR 0038](adr/0038-dns-and-ad-blocking.md)):

```
vex service-enable unbound
```

## Services and ports

| Service | DNS | Web interface | Listens on |
|---|---|---|---|
| Unbound | 5335 TCP and UDP | none | every IPv4 and IPv6 address |

Each answers this machine, private and link-local addresses (10/8, 172.16/12, 192.168/16, 169.254/16, fc00::/7, fe80::/10) and Tailscale's 100.64/10, and refuses the rest. While the [VPN](adr/0037-vpn.md) is connected or its kill switch is on, answers over IPv6 are blocked: give clients the machine's IPv4 address.

## Combinations

- Unbound alone: for clients that can name a port, such as `dig @192.168.1.10 -p 5335 example.org`. Routers and phones ask port 53 only.

## Port conflicts

A service whose port another program holds does not start. `systemctl status <unit>` and `journalctl -u <unit>` show "Address already in use", and `sudo ss -lntup` shows who holds the port. The units are `unbound`.
