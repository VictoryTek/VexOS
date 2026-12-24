# Network recipes (docs/adr/0022-network-settings.md).

# Use a static IPv4 address on the wired network and apply it (address as 192.168.1.10/24); dns is one server, default 1.1.1.1 and 9.9.9.9.
[group('Network')]
[arg('address', pattern='([0-9]{1,3}[.]){3}[0-9]{1,3}/[0-9]{1,2}', help='192.168.1.10/24')]
[arg('gateway', pattern='([0-9]{1,3}[.]){3}[0-9]{1,3}')]
[arg('dns', pattern='(([0-9]{1,3}[.]){3}[0-9]{1,3})?')]
static-ip-set address gateway dns='':
    sudo vexctl static-ip set {{ quote(address) }} {{ quote(gateway) }} {{ if dns == '' { '' } else { '--dns ' + quote(dns) } }} --rebuild

# Go back to DHCP on the wired network and apply it.
[group('Network')]
static-ip-remove:
    sudo vexctl static-ip remove --rebuild
