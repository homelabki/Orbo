#!/usr/bin/env python3
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Local stand-in for the speed test server (#61), so the QEMU test needs no internet:
#   speedtest-server.py <port>
# Listens on 127.0.0.1, which the VM reaches as 10.0.2.2 through QEMU's user network.
#   GET  /__down?bytes=N   N zero bytes
#   POST /__up             reads the body (Content-Length or chunked, as uclient-fetch sends it)
#   GET  /generate_204, /portal   204, and a redirect to /login: the captive portal check (#185)
#   GET  /stats            {"down": bytes sent, "up": bytes received, "get": n, "post": n}
import json
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

BLOCK = b"\0" * 65536
MAX = 200 * 1000 * 1000
lock = threading.Lock()
stats = {"down": 0, "up": 0, "get": 0, "post": 0}


def count(key, n):
    with lock:
        stats[key] += n


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        sys.stderr.write("%s %s\n" % (self.command, self.path))

    def reply(self, code, body, ctype="text/plain"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urlparse(self.path)
        if url.path == "/stats":
            with lock:
                body = json.dumps(stats).encode()
            return self.reply(200, body, "application/json")
        if url.path in ("/generate_204", "/portal"):
            self.send_response(204 if url.path == "/generate_204" else 302)
            if url.path == "/portal":
                self.send_header("Location", "/login?id=1")
                self.send_header("Content-Length", "0")
            self.end_headers()
            return None
        if url.path != "/__down":
            return self.reply(404, b"not found\n")
        try:
            n = int(parse_qs(url.query).get("bytes", ["0"])[0])
        except ValueError:
            n = -1
        if n < 0 or n > MAX:
            return self.reply(400, b"bad size\n")
        count("get", 1)
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(n))
        self.end_headers()
        left = n
        while left > 0:
            chunk = BLOCK if left >= len(BLOCK) else BLOCK[:left]
            self.wfile.write(chunk)
            count("down", len(chunk))
            left -= len(chunk)

    def read_body(self):
        if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
            total = 0
            while True:
                size = int(self.rfile.readline().split(b";")[0].strip() or b"0", 16)
                if size == 0:
                    while self.rfile.readline() not in (b"\r\n", b"\n", b""):
                        pass
                    return total
                left = size
                while left > 0:
                    got = len(self.rfile.read(min(left, 65536)))
                    if not got:
                        return total
                    left -= got
                    total += got
                self.rfile.readline()
        left = int(self.headers.get("Content-Length", "0"))
        total = 0
        while left > 0:
            got = len(self.rfile.read(min(left, 65536)))
            if not got:
                break
            left -= got
            total += got
        return total

    def do_POST(self):
        if urlparse(self.path).path != "/__up":
            return self.reply(404, b"not found\n")
        n = self.read_body()
        count("up", n)
        count("post", 1)
        self.reply(200, b"ok\n")


if __name__ == "__main__":
    srv = ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler)
    srv.daemon_threads = True
    srv.serve_forever()
