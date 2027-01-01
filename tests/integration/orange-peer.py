#!/usr/bin/env python3
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
"""The far end of a provider's line for router/tests/orange.uc, providers.uc and free.uc (#425): one of the VM's network
cards, whose Ethernet frames QEMU sends here as UDP datagrams. Everything is read and written byte by byte, so what the test
sees (VLAN tag, 802.1p priority, DSCP, DHCP options) is what a real line would.

    orange-peer.py <http port> <our udp port> <qemu udp port>

On the line's VLAN only: DHCPv4, DHCPv6 (prefix delegation), router advertisements, ARP, neighbour discovery and
ping. The TV service (router/tests/tv.uc, tv-bouygues.uc) is on VLAN 840 for Orange, on the line itself for the others:
IGMP is read, and two multicast streams are sent all the time between /stream/on and /stream/off, asked for or not.
HTTP, for the test inside the VM:
  /log, /clear          the frames received (JSON)
  /line/<name>          which line this is (LINES; orange at the start)
  /mode/ok, /mode/refuse
  /mode/relay           DHCPv4 renewals are answered from another address than the server's
  /mode/deaf            unicast DHCPv4 renewals get no answer
  /mode/silent          no DHCPv4 answer at all
  /stream/on, /stream/off
The line "free" has no IPv4: DHCPv6 delegates a prefix and describes a MAP-E tunnel (option 94), and a border relay
answers what comes through it: pings, UDP (sent back) and TCP (refused). Like a real relay, it drops what does not
come from the address and ports of the prefix ("good" in the log).
  /prefix/0, /prefix/1  which prefix is delegated; the other one is withdrawn
  /map/on, /map/off     whether option 94 is sent
  /mtu/<n>              MTU in the router advertisements (0: none)
  /push/<port>          a UDP packet from the Internet to that port of the shared address
  /burst                BURST large datagrams of the first stream, a few back to back as on a fast line
  /query                an IGMPv2 general query, as the provider's multicast router sends
No real login, no contact with any provider.
"""
import http.server
import json
import socket
import struct
import sys
import threading
import time

# vlan (None: untagged), server, client and mask, lease, what option 60 must start with, delegated prefix
LINES = {
    'orange': (832, '90.0.0.1', '90.0.0.77', '255.255.0.0', 600, b'', '2001:db8:aa00::', 56),
    'bouygues': (100, '89.0.0.1', '89.0.0.77', '255.255.255.0', 600, b'BYGTELIAD', '2001:db8:bb00::', 60),
    'free': (836, None, None, None, 0, None, None, 60),
    'sfr': (None, '10.12.0.2', '10.12.0.3', '255.255.255.254', 60, b'neufbox', '2001:db8:cc00::', 56),
}
# Free: prefix, shared address, PSID (which quarter of the ports), all documentation addresses. The prefix carries
# them: 2001:db8:dd00::/50 + 8 bits of 203.0.113.0/24 + 2 bits of PSID = /60.
FREE = (('2001:db8:dd00:50::', '203.0.113.1', 1), ('2001:db8:dd00:a0::', '203.0.113.2', 2))
FULL4, RELAY6 = '203.0.113.77', '2001:db8:ffff::1'
TV_VLANS, STREAMS, STREAM_PORT = {832: 840}, ('239.100.0.1', '239.100.0.2'), 5500
BURST = 200
MAC = bytes.fromhex('0200000000fe')
REFUSED4, RELAY4 = '172.19.3.4', '192.0.2.67'
GW6 = 'fe80::fe'
DUID = bytes.fromhex('00030001') + MAC
MODES = ('ok', 'refuse', 'relay', 'deaf', 'silent')

state = {'mode': 'ok', 'line': LINES['orange'], 'log': [], 'stream': False, 'prefix': 0, 'map': True, 'mtu': 0,
         'router': None}
lock = threading.Lock()
http_port, here, there = (int(x) for x in sys.argv[1:4])
wire = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
wire.bind(('127.0.0.1', here))


def answer_code():
    """Orange's return code, as in options 125 and 17."""
    return bytes.fromhex('0001000201ffffffffff' if state['mode'] == 'refuse' else '0001000000ffffffffff')


def ip4(s):
    return socket.inet_aton(s)


def ip6(s):
    return socket.inet_pton(socket.AF_INET6, s)


def checksum(data):
    if len(data) % 2:
        data += b'\0'
    n = sum(struct.unpack(f'!{len(data) // 2}H', data))
    while n >> 16:
        n = (n & 0xffff) + (n >> 16)
    return ~n & 0xffff


def send(dst, ethertype, payload, tv=False):
    vlan = state['line'][0]
    if tv:
        vlan = TV_VLANS.get(vlan, vlan)
    tag = b'' if vlan is None else struct.pack('!HH', 0x8100, vlan)
    frame = dst + MAC + tag + struct.pack('!H', ethertype) + payload
    wire.sendto(frame.ljust(64, b'\0'), ('127.0.0.1', there))


def packet4(src, dst, proto, payload, flags=0):
    head = struct.pack('!BBHHHBBH4s4s', 0x45, 0, 20 + len(payload), 0, flags, 64, proto, 0, ip4(src), ip4(dst))
    return head[:10] + struct.pack('!H', checksum(head)) + head[12:] + payload


def send4(dst_mac, src, dst, proto, payload, tv=False, flags=0):
    send(dst_mac, 0x0800, packet4(src, dst, proto, payload, flags), tv)


def send6(dst_mac, src, dst, proto, payload, at):
    """`at`: where the checksum is in the payload (None: it has none)."""
    pseudo = ip6(src) + ip6(dst) + struct.pack('!II', len(payload), proto)
    if at is not None:
        payload = payload[:at] + struct.pack('!H', checksum(pseudo + payload) or 0xffff) + payload[at + 2:]
    send(dst_mac, 0x86dd, struct.pack('!IHBB', 0x60000000, len(payload), proto, 255) + ip6(src) + ip6(dst) + payload)


def tlv4(data):
    out, i = {}, 0
    while i < len(data) and data[i] != 255:
        if data[i] == 0:
            i += 1
            continue
        out[data[i]] = out.get(data[i], b'') + data[i + 2:i + 2 + data[i + 1]]
        i += 2 + data[i + 1]
    return out


def tlv6(data):
    out, i = [], 0
    while i + 4 <= len(data):
        code, n = struct.unpack('!HH', data[i:i + 4])
        out.append((code, data[i + 4:i + 4 + n]))
        i += 4 + n
    return out


def dhcp4(src_mac, data, rec):
    _, server, host, mask, lease, vendor, _, _ = state['line']
    opts = tlv4(data[240:])
    kind = opts.get(53, b'\0')[0]
    no_ipv4 = vendor is None
    rec.update(kind='dhcp4', type=kind, options={str(k): v.hex() for k, v in opts.items()},
               broadcast=bool(data[10] & 0x80), chaddr=data[28:34].hex())
    if kind == 3 and data[12:16] != b'\0' * 4:
        rec['renew'] = 'broadcast' if rec['dst'] == '255.255.255.255' else 'unicast'
    mode, renew = state['mode'], rec.get('renew')
    if no_ipv4 or kind not in (1, 3) or mode == 'silent' or (mode == 'deaf' and renew == 'unicast') or \
            not opts.get(60, b'').startswith(vendor):
        return
    addr, gw = (REFUSED4, '172.19.0.1') if mode == 'refuse' else (host, server)
    if kind == 3 and 50 in opts and opts[50] != ip4(addr):
        reply, kind_out = b'', 6
    else:
        kind_out = {1: 2, 3: 5}[kind]
        reply = b'\x01\x04' + ip4(mask) + b'\x03\x04' + ip4(gw) + b'\x06\x04' + ip4(gw) + \
            b'\x33\x04' + struct.pack('!I', lease) + bytes([125, 5 + len(answer_code())]) + \
            struct.pack('!IB', 1368, len(answer_code())) + answer_code()
    boot = struct.pack('!BBBB4sHH4s4s4s4s', 2, 1, 6, 0, data[4:8], 0, 0x8000, b'\0' * 4,
                       ip4(addr), ip4(gw), b'\0' * 4) + data[28:44] + b'\0' * 192
    body = boot + bytes.fromhex('63825363') + bytes([53, 1, kind_out]) + b'\x36\x04' + ip4(gw) + reply + b'\xff'
    rec['answered'] = True
    send4(src_mac, RELAY4 if renew and mode == 'relay' else gw, rec['ip_src'] if renew else '255.255.255.255', 17,
          struct.pack('!HHHH', 67, 68, 8 + len(body), 0) + body)


def dhcp6(src_mac, src, data, rec):
    opts = tlv6(data[4:])
    rec.update(kind='dhcp6', type=data[0], options={str(k): v.hex() for k, v in opts})
    prefix, bits = state['line'][6:]
    free = prefix is None
    if free:
        prefix = FREE[state['prefix']][0]
    kind_out = {1: 2, 3: 7, 5: 7, 6: 7, 8: 7}.get(data[0])
    if not kind_out:
        return
    have = dict(opts)
    out = b''
    for code, value in ((1, have.get(1, b'')), (2, DUID),
                        (17, struct.pack('!I', 1368) + bytes.fromhex('000a') +
                         answer_code())):
        out += struct.pack('!HH', code, len(value)) + value
    if free and state['map'] and struct.pack('!H', 94) in [have.get(6, b'')[i:i + 2] for i in range(0, 200, 2)]:
        out += map_e()
    if 25 in have and state['mode'] != 'refuse':
        ia = struct.pack('!HHIIB', 26, 25, 600, 900, bits) + ip6(prefix)
        if free:
            ia += struct.pack('!HHIIB', 26, 25, 0, 0, bits) + ip6(FREE[1 - state['prefix']][0])
        value = have[25][:4] + struct.pack('!II', 300, 480) + ia
        out += struct.pack('!HH', 25, len(value)) + value
    body = bytes([kind_out]) + data[1:4] + out
    send6(src_mac, GW6, src, 17, struct.pack('!HHHH', 547, 546, 8 + len(body), 0) + body, 6)


def icmp6(src_mac, src, dst, hop, data, rec):
    rec.update(kind={133: 'rs', 135: 'ns', 136: 'na', 128: 'ping6'}.get(data[0], 'icmp6'), hop=hop)
    if data[0] == 133:
        to = src if src != '::' else 'ff02::1'
        body = bytes([134, 0, 0, 0, 64, 0xc0]) + struct.pack('!HII', 1800, 0, 0) + b'\x01\x01' + MAC
        if state['mtu']:
            body += struct.pack('!BBHI', 5, 1, 0, state['mtu'])
        send6(src_mac, GW6, to, 58, body, 2)
    elif data[0] == 135:
        rec['target'] = socket.inet_ntop(socket.AF_INET6, data[8:24])
        if rec['target'] == GW6 and src != '::':
            send6(src_mac, GW6, src, 58, bytes([136, 0, 0, 0, 0xe0, 0, 0, 0]) + data[8:24] + b'\x02\x01' + MAC, 2)
    elif data[0] == 128:
        send6(src_mac, dst, src, 58, bytes([129, 0, 0, 0]) + data[4:], 2)


def map_e():
    """DHCPv6 option 94 (RFC 7598): the rule, with its port parameters (no offset), and the relay. No PSID length: the
    prefix says which ports are the router's."""
    ports = struct.pack('!HHBBH', 93, 4, 0, 0, 0)
    rule = bytes([0, 10, 24]) + ip4('203.0.113.0') + bytes([50]) + ip6('2001:db8:dd00::')[:7] + ports
    body = struct.pack('!HH', 89, len(rule)) + rule + struct.pack('!HH', 90, 16) + ip6(RELAY6)
    return struct.pack('!HH', 94, len(body)) + body


def endpoint(address):
    """The router's end of the tunnel for this IPv4 address: RFC 7597 for a shared one, Free's own for a full one."""
    prefix, shared, psid = FREE[state['prefix']]
    tail = b'\0\0' + ip4(shared) + struct.pack('!H', psid) if address == shared else bytes.fromhex('0000ffffffff0000')
    return ip6(prefix)[:8] + tail


def tunnel_send(packet, address):
    send6(state['router'], RELAY6, socket.inet_ntop(socket.AF_INET6, endpoint(address)), 4, packet, None)


def relay(src_mac, outer, p, rec):
    """An IPv4 packet that came through the tunnel."""
    n, state['router'] = (p[0] & 15) * 4, src_mac
    src, dst, proto = socket.inet_ntoa(p[12:16]), socket.inet_ntoa(p[16:20]), p[9]
    d = p[n:struct.unpack('!H', p[2:4])[0]]
    rec.update(kind='tunnel', inner_src=src, inner_dst=dst, inner_proto=proto, inner_len=len(p), inner_ok=checksum(p[:n]) == 0,
               fragment=bool(struct.unpack('!H', p[6:8])[0] & 0x3fff))
    if rec['fragment']:
        return
    if proto == 1:
        rec['icmp'] = d[0]
        # The identifier of a ping counts as its port; an error is about a packet that was sent to one.
        port = struct.unpack('!H', d[4:6])[0] if d[0] in (0, 8) else struct.unpack('!H', d[30:32])[0]
    else:
        port, to = struct.unpack('!HH', d[:4])
    _, shared, psid = FREE[state['prefix']]
    rec.update(port=port, good=outer == endpoint(src) and (src == FULL4 or (src == shared and port >> 14 == psid)))
    if proto == 6 and d[13] & 2:
        i, end = 20, (d[12] >> 4) * 4
        while i < end and d[i]:
            if d[i] == 1:
                i += 1
                continue
            if d[i] == 2:
                rec['mss'] = struct.unpack('!H', d[i + 2:i + 4])[0]
            i += d[i + 1]
    if not rec['good']:
        return
    if proto == 1 and d[0] == 8:
        answer = b'\0\0\0\0' + d[4:]
        tunnel_send(packet4(dst, src, 1, answer[:2] + struct.pack('!H', checksum(answer)) + answer[4:]), src)
    elif proto == 17:
        tunnel_send(packet4(dst, src, 17, struct.pack('!HHHH', to, port, len(d), 0) + d[8:]), src)
    elif proto == 6 and d[13] & 2:
        seq = (struct.unpack('!I', d[4:8])[0] + 1) & 0xffffffff
        t = struct.pack('!HHIIBBHHH', to, port, 0, seq, 0x50, 0x14, 0, 0, 0)
        total = checksum(ip4(dst) + ip4(src) + struct.pack('!HH', 6, len(t)) + t)
        tunnel_send(packet4(dst, src, 6, t[:16] + struct.pack('!H', total) + t[18:]), src)


def push(port):
    data = b'orbo'
    address = FREE[state['prefix']][1]
    if state['router']:
        tunnel_send(packet4('198.51.100.9', address, 17, struct.pack('!HHHH', 4000, port, 8 + len(data), 0) + data), address)


def igmp(data, rec):
    """`groups`: asked for, `left`: given up."""
    rec.update(kind='igmp', type=data[0], groups=[], left=[])
    if data[0] in (0x12, 0x16, 0x17):
        rec['left' if data[0] == 0x17 else 'groups'].append(socket.inet_ntoa(data[4:8]))
    elif data[0] == 0x22:
        i = 8
        for _ in range(struct.unpack('!H', data[6:8])[0]):
            kind, aux, sources = struct.unpack('!BBH', data[i:i + 4])
            # "include" without a source is how IGMPv3 leaves a group.
            left = kind in (1, 3) and not sources
            rec['left' if left else 'groups'].append(socket.inet_ntoa(data[i + 4:i + 8]))
            i += 8 + 4 * sources + 4 * aux


def group_mac(group):
    return bytes.fromhex('01005e') + bytes([ip4(group)[1] & 0x7f]) + ip4(group)[2:]


def burst():
    """Like a real channel: 1328 bytes, not to be fragmented, with a UDP checksum (packets without one are never merged)."""
    group, source, size = STREAMS[0], '193.0.2.10', 1336
    head = struct.pack('!HHH', STREAM_PORT, STREAM_PORT, size)
    data = b'orbo tv ' * 166
    check = checksum(ip4(source) + ip4(group) + struct.pack('!HH', 17, size) + head + b'\0\0' + data) or 0xffff
    for i in range(BURST):
        send4(group_mac(group), source, group, 17, head + struct.pack('!H', check) + data, True, 0x4000)
        if i % 8 == 7:
            time.sleep(0.01)


def query():
    data = bytes([0x11, 10, 0, 0]) + b'\0' * 4
    send4(group_mac('224.0.0.1'), state['line'][1], '224.0.0.1', 2, data[:2] + struct.pack('!H', checksum(data)) + data[4:], True)


def stream():
    while True:
        time.sleep(0.1)
        if not state['stream']:
            continue
        for group in STREAMS:
            data = b'orbo tv ' * 40
            send4(group_mac(group), '193.0.2.10', group, 17,
                  struct.pack('!HHHH', STREAM_PORT, STREAM_PORT, 8 + len(data), 0) + data, True)


def frame(f):
    src_mac, tag = f[6:12], struct.unpack('!H', f[12:14])[0]
    rec = {'at': time.monotonic(), 'src': src_mac.hex(), 'vlan': None, 'pcp': None, 'kind': 'other'}
    if tag == 0x8100:
        tci, tag = struct.unpack('!HH', f[14:18])
        rec.update(vlan=tci & 0xfff, pcp=tci >> 13)
        body = f[18:]
    else:
        body = f[14:]
    ours = rec['vlan'] == state['line'][0]
    if tag == 0x0806:
        rec['kind'] = 'arp'
        if ours and state['line'][1] and body[6:8] == b'\0\1' and body[24:28] in (ip4(state['line'][1]), ip4('172.19.0.1')):
            send(src_mac, 0x0806, body[:6] + b'\0\2' + MAC + body[24:28] + body[8:18])
    elif tag == 0x0800:
        n = (body[0] & 15) * 4
        rec.update(kind='ip4', dscp=body[1] >> 2, proto=body[9], ok=checksum(body[:n]) == 0,
                   dst=socket.inet_ntoa(body[16:20]), ip_src=socket.inet_ntoa(body[12:16]))
        data = body[n:struct.unpack('!H', body[2:4])[0]]
        if body[9] == 17 and data[:4] == struct.pack('!HH', 68, 67):
            if ours:
                dhcp4(src_mac, data[8:], rec)
        elif body[9] == 2:
            igmp(data, rec)
        elif body[9] == 1 and data[0] == 8 and ours:
            answer = b'\0\0\0\0' + data[4:]
            answer = answer[:2] + struct.pack('!H', checksum(answer)) + answer[4:]
            send4(src_mac, rec['dst'], rec['ip_src'], 1, answer)
    elif tag == 0x86dd:
        size, proto, hop = struct.unpack('!HBB', body[4:8])
        src, dst = (socket.inet_ntop(socket.AF_INET6, body[a:a + 16]) for a in (8, 24))
        rec.update(kind='ip6', dscp=((body[0] & 15) << 2) | (body[1] >> 6), proto=proto, ip_src=src, dst=dst)
        data = body[40:40 + size]
        if proto == 17 and data[:4] == struct.pack('!HH', 546, 547):
            if ours:
                dhcp6(src_mac, src, data[8:], rec)
        elif proto == 58 and ours:
            icmp6(src_mac, src, dst, hop, data, rec)
        elif proto == 4 and ours and dst == RELAY6 and state['line'][6] is None:
            relay(src_mac, body[8:24], data, rec)
    return rec


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with lock:
            if self.path == '/clear':
                state['log'] = []
            elif self.path.startswith('/mode/') and self.path[6:] in MODES:
                state['mode'] = self.path[6:]
            elif self.path.startswith('/line/') and self.path[6:] in LINES:
                state['line'] = LINES[self.path[6:]]
            elif self.path in ('/stream/on', '/stream/off'):
                state['stream'] = self.path == '/stream/on'
            elif self.path in ('/prefix/0', '/prefix/1'):
                state['prefix'] = int(self.path[8:])
            elif self.path in ('/map/on', '/map/off'):
                state['map'] = self.path == '/map/on'
            elif self.path.startswith('/mtu/'):
                state['mtu'] = int(self.path[5:])
            elif self.path.startswith('/push/'):
                push(int(self.path[6:]))
            elif self.path == '/burst':
                burst()
            elif self.path == '/query':
                query()
            out = json.dumps(state['log']).encode()
        self.send_response(200)
        self.send_header('Content-Length', str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    def log_message(self, *_):
        pass


def main():
    server = http.server.ThreadingHTTPServer(('127.0.0.1', http_port), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    threading.Thread(target=stream, daemon=True).start()
    while True:
        data = wire.recv(65536)
        with lock:
            try:
                state['log'].append(frame(data))
            except (IndexError, struct.error) as e:
                state['log'].append({'kind': 'broken', 'error': str(e), 'hex': data[:64].hex()})
            del state['log'][:-2000]


if __name__ == '__main__':
    main()
