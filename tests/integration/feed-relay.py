#!/usr/bin/env python3
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
"""Relay of downloads.openwrt.org for the QEMU suite.

usage: feed-relay.py <cache-dir> <port-file>

The VM's apk gives up as soon as a download is cut ("Connection aborted"), which fails tests that have
nothing to do with it. This relay passes the bytes on as they come, resumes a cut download where it
stopped (Range), and keeps each file for the rest of the run. Signatures are still checked by apk in the VM.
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
TRIES = 8  # in a row without a single new byte
cache, port_file = sys.argv[1], sys.argv[2]
os.makedirs(cache, exist_ok=True)
files = {}
files_guard = threading.Lock()


class Download(threading.Thread):
    """One file, downloaded in the background; readers follow it with wait()."""

    def __init__(self, path):
        super().__init__(daemon=True)
        self.path = path
        self.name_on_disk = os.path.join(cache, hashlib.sha256(path.encode()).hexdigest())
        self.changed = threading.Condition()
        self.size = None  # known with the first answer
        self.have = 0
        self.etag = None
        self.error = None  # HTTP status for the VM

    def wait(self, ready):
        with self.changed:
            self.changed.wait_for(lambda: self.error or ready())

    def update(self, **values):
        with self.changed:
            for k, v in values.items():
                setattr(self, k, v)
            self.changed.notify_all()

    def part(self, out):
        """One request, from the first missing byte."""
        req = urllib.request.Request(UPSTREAM + self.path)
        if self.have:
            req.add_header("Range", f"bytes={self.have}-")
            if self.etag:
                req.add_header("If-Range", self.etag)
        with urllib.request.urlopen(req, timeout=15) as r:
            if self.have:
                total = r.headers.get("Content-Range", "").rpartition("/")[2]
                if r.status != 206 or total != str(self.size):
                    raise OSError(f"cannot resume: status {r.status}, total {total or 'unknown'}")
            else:
                self.etag = r.headers.get("ETag")
                if r.headers.get("Content-Length") is None:
                    raise OSError("no Content-Length")
                self.update(size=int(r.headers["Content-Length"]))
            while self.have < self.size:
                data = r.read1(65536)
                if not data:
                    raise OSError("cut")
                out.write(data)
                out.flush()
                self.update(have=self.have + len(data))

    def run(self):
        failed = 0
        with open(self.name_on_disk, "wb") as out:
            while self.size is None or self.have < self.size:
                before = self.have
                try:
                    self.part(out)
                except urllib.error.HTTPError as e:
                    if e.code < 500 and e.code != 429:
                        return self.update(error=e.code)
                    why = e
                except Exception as e:  # cut, timeout, DNS
                    why = e
                else:
                    continue
                failed = 1 if self.have > before else failed + 1
                print(f"{self.path}: {why} at {self.have} of {self.size} bytes, try again", flush=True)
                if failed >= TRIES:
                    print(f"gave up on {self.path}", flush=True)
                    return self.update(error=502)
                time.sleep(min(failed, 5))


def download(path):
    with files_guard:
        d = files.get(path)
        if d is None or d.error:  # a failed file gets a new chance
            d = files[path] = Download(path)
            d.start()
        return d


class Handler(http.server.BaseHTTPRequestHandler):
    def reply(self, body):
        path = self.path.split("?")[0]
        if not re.fullmatch(r"/[A-Za-z0-9._~+/%-]*", path) or ".." in path:
            return self.send_error(400)
        d = download(path)
        d.wait(lambda: d.size is not None)
        if d.size is None:
            return self.send_error(d.error)
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(d.size))
        self.end_headers()
        if not body:
            return
        sent = 0
        try:
            with open(d.name_on_disk, "rb") as f:
                while sent < d.size:
                    d.wait(lambda: d.have > sent)
                    data = f.read(65536)
                    if not data:
                        break  # gave up: the VM sees a cut download
                    self.wfile.write(data)
                    sent += len(data)
        except (BrokenPipeError, ConnectionResetError):
            print(f"the VM hung up on {path} at {sent} of {d.size} bytes", flush=True)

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
