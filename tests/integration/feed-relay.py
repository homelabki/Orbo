#!/usr/bin/env python3
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
"""Relay of downloads.openwrt.org for the QEMU suite.

usage: feed-relay.py <cache-dir> <port-file>

The VM's apk gives up as soon as a download is cut ("Connection aborted"), which fails tests that have
nothing to do with it. This relay fetches each file whole, checks its length, tries again when it is cut,
keeps it for the rest of the run, and only then answers. Signatures are still checked by apk in the VM.
Listens on 127.0.0.1 (the VM reaches it as 10.0.2.2) and writes its port to <port-file>.
"""
import hashlib
import http.server
import os
import re
import sys
import threading
import time
import urllib.error
import urllib.request

UPSTREAM = os.environ.get("ORBO_FEED_UPSTREAM", "https://downloads.openwrt.org")
TRIES = 6
cache, port_file = sys.argv[1], sys.argv[2]
os.makedirs(cache, exist_ok=True)
locks = {}
locks_guard = threading.Lock()


def fetch(path):
    """The local copy of `path`, downloaded if needed. Raises HTTPError (4xx) or OSError."""
    name = os.path.join(cache, hashlib.sha256(path.encode()).hexdigest())
    with locks_guard:
        lock = locks.setdefault(path, threading.Lock())
    with lock:
        if os.path.exists(name):
            return name
        for n in range(1, TRIES + 1):
            try:
                with urllib.request.urlopen(UPSTREAM + path, timeout=20) as r:
                    want = r.headers.get("Content-Length")
                    data = r.read()
                if want is not None and len(data) != int(want):
                    raise OSError(f"cut at {len(data)} of {want} bytes")
                with open(name + ".part", "wb") as f:
                    f.write(data)
                os.replace(name + ".part", name)
                return name
            except urllib.error.HTTPError as e:
                if e.code < 500 and e.code != 429 or n == TRIES:
                    raise
                err = e
            except Exception as e:  # cut, timeout, DNS
                if n == TRIES:
                    raise OSError(str(e)) from e
                err = e
            print(f"try {n} of {TRIES} failed for {path}: {err}", flush=True)
            time.sleep(min(2**n, 15))


class Handler(http.server.BaseHTTPRequestHandler):
    def reply(self, body):
        path = self.path.split("?")[0]
        if not re.fullmatch(r"/[A-Za-z0-9._~+/%-]*", path) or ".." in path:
            return self.send_error(400)
        try:
            name = fetch(path)
        except urllib.error.HTTPError as e:
            return self.send_error(e.code)
        except OSError as e:
            print(f"gave up on {path}: {e}", flush=True)
            return self.send_error(502)
        with open(name, "rb") as f:
            data = f.read()
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if body:
            self.wfile.write(data)

    def do_GET(self):
        self.reply(True)

    def do_HEAD(self):
        self.reply(False)

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(port_file + ".part", "w") as f:
    f.write(str(server.server_port))
os.replace(port_file + ".part", port_file)
server.serve_forever()
