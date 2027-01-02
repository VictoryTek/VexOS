# DNS and ad blocking

The DNS services are off until enabled ([ADR 0038](adr/0038-dns-and-ad-blocking.md)):

```
vex service-enable unbound
vex service-enable adguard   # or pihole
```

## Services and ports

| Service | DNS | Web interface | Listens on |
|---|---|---|---|
| Unbound | 5335 TCP and UDP | none | every IPv4 and IPv6 address |
| AdGuard Home (`adguard`) | 53 TCP and UDP | 3080 | every address |
| Pi-hole (`pihole`) | 53 TCP and UDP | 8053 | DNS on every address, the web interface on IPv4 only |

Each answers this machine, private and link-local addresses (10/8, 172.16/12, 192.168/16, 169.254/16, fc00::/7, fe80::/10) and Tailscale's 100.64/10, and refuses the rest. While the [VPN](adr/0037-vpn.md) is connected or its kill switch is on, answers over IPv6 are blocked: give clients the machine's IPv4 address.

## Combinations

- Unbound alone: for clients that can name a port, such as `dig @192.168.1.10 -p 5335 example.org`. Routers and phones ask port 53 only.

- AdGuard Home alone: blocks, and asks Quad9 over HTTPS.
- AdGuard Home and Unbound: blocks, and Unbound asks the name servers itself.
- Pi-hole alone: blocks, and asks Quad9.
- Pi-hole and Unbound: blocks, and Unbound asks the name servers itself.
- AdGuard Home and Pi-hole together are refused: both want port 53.

Then give this machine's address as the DNS server in your router's DHCP settings, or on each client. Give the machine a fixed address first (`vexos.network.staticWired`, or a reservation in the router). This machine itself keeps the network's DNS servers; `vexos.network.staticWired.dns` changes them for a fixed address.

## AdGuard Home login

Open `http://<address>:3080` and log in as `admin` with the password from:

```bash
sudo cat /var/lib/private/AdGuardHome/initial-password
```

The web interface cannot change it. To set another, make a hash with `nix run nixpkgs#mkpasswd -- -m bcrypt`, put it in `users` in `/var/lib/private/AdGuardHome/AdGuardHome.yaml` while `adguardhome.service` is stopped, and delete `initial-password`.

## Pi-hole login

Open `http://<address>:8053` and log in with the password from:

```bash
sudo cat /var/lib/pihole/web-password.env
```

To set another, change it in that file and run `sudo systemctl restart pihole-ftl`. Lists and domains are managed in the interface; other settings are read-only there. Pi-hole does not forward names ending in `.lan`. The lists are fetched when Pi-hole starts and every week, so the first start needs the internet. To stop using the list VexOS adds, disable it in the interface: a deleted one is added again.

## Port conflicts

A service whose port another program holds does not start. `systemctl status <unit>` and `journalctl -u <unit>` show "Address already in use", and `sudo ss -lntup` shows who holds the port. Pi-hole is the exception: it keeps running with only its web interface, or only DNS, so check `ss` and `journalctl -u pihole-ftl` when one of them does not answer. The units are `unbound`, `adguardhome` and `pihole-ftl`.

While AdGuard Home or Pi-hole is enabled:

- systemd-resolved does not listen on 127.0.0.53, and `/etc/resolv.conf` names the network's DNS servers. Most programs still ask resolved, through glibc. One that reads `resolv.conf` itself, such as `dig` or a program built with Go's own resolver, asks those servers in turn: it does not follow per-connection rules such as a VPN's or Tailscale's own names, and while the [VPN](adr/0037-vpn.md) is connected, with or without its kill switch, the network's DNS servers are blocked and it waits for them to time out, or fails.
- The DNS of Podman's container networks listens on 5453, and containers are redirected to it. Containers that are running while a blocker is enabled or disabled keep the old port, and after disabling it they cannot resolve names: reboot once after either.
- A program that wants port 53 on one address does not get it, such as libvirt's `default` network.
- While the [VPN](adr/0037-vpn.md) is connected, clients on the LAN are still answered, and the queries to Quad9 or the name servers leave through the tunnel.
