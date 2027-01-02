"""A stand-in for PIA's API, the WireGuard end of it and a public web host."""

import base64
import json
import socket
import ssl
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

API = "203.0.113.1"
PUBLIC = "203.0.113.10"
LOGIN = base64.b64encode(b"p1234567:pia-secret").decode()
SERVER = {"ip": API, "cn": "wg-test"}
REGIONS = {
    "regions": [
        {
            "id": "test",
            "name": "Test",
            "country": "XX",
            "offline": False,
            "port_forward": False,
            "servers": {
                "meta": [{"ip": API, "cn": "meta-test"}],
                "wg": [SERVER],
                "ovpnudp": [SERVER],
                "ovpntcp": [SERVER],
            },
        }
    ]
}


class Api(BaseHTTPRequestHandler):
    def reply(self, body):
        data = (body + "\n").encode()
        self.send_response(200)
        # Without it the end of a TLS reply is the connection dropping.
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        url = urlsplit(self.path)
        query = parse_qs(url.query)
        if url.path == "/vpninfo/servers/v6":
            self.reply(json.dumps(REGIONS))
        elif url.path == "/authv3/generateToken":
            ok = self.headers["Authorization"] == "Basic " + LOGIN
            self.reply(json.dumps({"token": "t" * 100} if ok else {}))
        elif url.path == "/addKey" and query["pt"] == ["t" * 100]:
            subprocess.run(
                ["wg", "set", "wg0", "peer", query["pubkey"][0],
                 "allowed-ips", "10.9.0.2/32"],
                check=True,
            )
            key = subprocess.check_output(["wg", "show", "wg0", "public-key"])
            self.reply(json.dumps({
                "status": "OK",
                "peer_ip": "10.9.0.2",
                "server_key": key.decode().strip(),
                "server_port": 1337,
            }))
        else:
            self.send_error(404)


class WhoAmI(BaseHTTPRequestHandler):
    """Answers with the caller's address: the tunnel's or the LAN's."""

    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(self.client_address[0].encode())


def serve(address, handler, context=None):
    server = ThreadingHTTPServer(address, handler)
    if context:
        server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()


tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
tls.load_cert_chain(sys.argv[1], sys.argv[2])
serve((API, 443), Api, tls)
serve((API, 1337), Api, tls)
serve(("0.0.0.0", 80), WhoAmI)

# Every datagram's source, so a packet outside the tunnel is on record. The
# reply makes the flow an established connection to the sender's firewall.
udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
udp.bind((PUBLIC, 9999))
with open("/run/udp-sources", "a", buffering=1) as seen:
    while True:
        sender = udp.recvfrom(100)[1]
        seen.write(sender[0] + "\n")
        udp.sendto(b"x", sender)
