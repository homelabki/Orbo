#!/usr/bin/env python3
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# mdns (#317): asks the router's umdns over QEMU's UDP port forward, the way a phone or a Mac would
# but with the "unicast response" bit set (QEMU's user network carries no multicast).
#   mdns-query.py <port> <hostname>
# Checks <hostname>.local → A 192.168.1.1 and _http._tcp / _https._tcp → SRV on 8888 / 8889.
# Prints "ok - ..." / "not ok - ..." lines; exit 0 when every check passed.
import socket
import struct
import sys

port, host = int(sys.argv[1]), sys.argv[2]
TYPE_A, TYPE_PTR, TYPE_SRV = 1, 12, 33
QU = 0x8001  # class IN with the unicast-response bit


def qname(name):
    out = b''
    for label in name.rstrip('.').split('.'):
        out += bytes([len(label)]) + label.encode()
    return out + b'\0'


def read_name(buf, off):
    labels, jumped, end = [], False, off
    for _ in range(64):
        n = buf[off]
        if n & 0xC0 == 0xC0:
            if not jumped:
                end = off + 2
            off, jumped = ((n & 0x3F) << 8) | buf[off + 1], True
            continue
        if n == 0:
            if not jumped:
                end = off + 1
            break
        labels.append(buf[off + 1:off + 1 + n].decode(errors='replace'))
        off += 1 + n
    return '.'.join(labels), end


def records(buf):
    _, _, qd, an, ns, ar = struct.unpack('!6H', buf[:12])
    off = 12
    for _ in range(qd):
        _, off = read_name(buf, off)
        off += 4
    out = []
    for _ in range(an + ns + ar):
        name, off = read_name(buf, off)
        rtype, _, _, rdlen = struct.unpack('!HHIH', buf[off:off + 10])
        off += 10
        rdata = buf[off:off + rdlen]
        if rtype == TYPE_A and rdlen == 4:
            out.append((name.lower(), 'A', socket.inet_ntoa(rdata)))
        elif rtype == TYPE_SRV:
            out.append((name.lower(), 'SRV', struct.unpack('!3H', rdata[:6])[2]))
        elif rtype == TYPE_PTR:
            out.append((name.lower(), 'PTR', read_name(buf, off)[0].lower()))
        off += rdlen
    return out


def ask(name, qtype, tries=5):
    """Every record the router sends back for one question (several packets may come)."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(('127.0.0.1', 0))
    s.settimeout(2)
    got = []
    try:
        for _ in range(tries):
            s.sendto(struct.pack('!6H', 0, 0, 1, 0, 0, 0) + qname(name) + struct.pack('!HH', qtype, QU), ('127.0.0.1', port))
            try:
                while True:
                    got += records(s.recv(4096))
                    s.settimeout(0.5)
            except socket.timeout:
                pass
            if got:
                break
            s.settimeout(2)
    finally:
        s.close()
    return got


fails = 0


def check(desc, ok, detail):
    global fails
    print(('ok - ' if ok else 'not ok - ') + desc + ('' if ok else f' (got {detail})'))
    fails += 0 if ok else 1


name = f'{host}.local'
a = ask(name, TYPE_A)
check(f'{name} → A 192.168.1.1', (name.lower(), 'A', '192.168.1.1') in a, a)
a = ask(name.upper(), TYPE_A)
check(f'{name.upper()} (other case) → A 192.168.1.1', any(r[1:] == ('A', '192.168.1.1') for r in a), a)
for svc, want in (('_http._tcp.local', 8888), ('_https._tcp.local', 8889)):
    r = ask(svc, TYPE_PTR)
    check(f'{svc} → SRV port {want}', any(x[1] == 'SRV' and x[2] == want for x in r), r)
sys.exit(1 if fails else 0)
