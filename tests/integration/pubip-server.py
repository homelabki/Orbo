#!/usr/bin/env python3
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Local stand-in for RIPEstat (public address, #426), so the QEMU test asks nobody outside:
#   pubip-server.py <cert> <key> <port of line 1> <port of line 2>
# HTTPS on 127.0.0.1. The router test sends what leaves by each uplink to that uplink's port, so the
# address answered (documentation ranges) tells which way a request really left.
#   GET /data/<call>/data.json[?resource=<ip>]   the five data calls Orbo uses
#   GET /stats                                   {"lines": [requests per port], "bad": requests with
#                                                 anything but that line's address}
import json
import ssl
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

LINES = [
    ("203.0.113.7", "203.0.113.0/24", 64500, "EXAMPLE-ONE - Example Télécom", "FR"),
    ("198.51.100.77", "198.51.100.0/24", 64501, "EXAMPLE-TWO - Example Cable", ""),
]
stats = {"lines": [0, 0], "bad": 0}
lock = threading.Lock()


def handler(n):
    ip, prefix, asn, holder, country = LINES[n]
    data = {
        "whats-my-ip": {"ip": ip},
        "prefix-overview": {"resource": prefix, "asns": [{"asn": asn, "holder": holder}]},
        "reverse-dns-ip": {"result": ["host.example.net"]},
        "maxmind-geo-lite": {"located_resources": [{"locations": [{"country": country, "city": "Lyon"}]}]},
        "rir-geo": {"located_resources": [{"location": "NL"}]},
    }

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            sys.stderr.write("line %d %s %s\n" % (n + 1, self.path, self.headers.get("User-Agent")))

        def do_GET(self):
            url = urlparse(self.path)
            call = url.path.split("/")[2] if url.path.startswith("/data/") else ""
            if url.path == "/stats":
                body = stats
            elif call in data:
                wanted = {} if call == "whats-my-ip" else {"resource": [ip]}
                with lock:
                    stats["lines"][n] += 1
                    if parse_qs(url.query) != wanted:
                        stats["bad"] += 1
                body = {"status": "ok", "status_code": 200, "data": data[call]}
            else:
                self.send_error(404)
                return
            out = json.dumps(body).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(out)))
            self.end_headers()
            self.wfile.write(out)

    return Handler


if __name__ == "__main__":
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(sys.argv[1], sys.argv[2])
    for i, port in enumerate(sys.argv[3:5]):
        srv = ThreadingHTTPServer(("127.0.0.1", int(port)), handler(i))
        srv.daemon_threads = True
        # The handshake happens in the connection's own thread, not while accepting.
        srv.socket = ctx.wrap_socket(srv.socket, server_side=True, do_handshake_on_connect=False)
        threading.Thread(target=srv.serve_forever).start()
