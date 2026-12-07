#!/usr/bin/env python3
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Generates router/lib/orbo/oui.uc, the offline vendor table of the client inventory (#40), from
# the IEEE MA-L registry (oui.csv). Run it by hand when the registry should be refreshed and commit
# the result; nothing downloads anything at build time or on the router.
#
#   scripts/gen-oui.py <oui.csv> [router/lib/orbo/oui.uc]
#
# Where to get oui.csv: https://standards-oui.ieee.org/oui/oui.csv (the IEEE site often refuses
# scripted downloads; Debian's `ieee-data` package ships the same file as
# /usr/share/ieee-data/oui.csv).
#
# The full registry (about 40,000 prefixes, 20,000 organisations) would not fit the 60 KB budget,
# so only the makers that show up on home networks are kept (RULES below, about 15,000 prefixes),
# each under a short display name. Everything else is looked up as unknown.
#
# Encoding, one string per vendor: "<name>|<prefixes>". The vendor's 24-bit prefixes are sorted and
# delta-encoded (the first one from 0); each delta is a base-32 varint written most significant
# group first, one character per 5 bits, in the alphabet ALPHABET: a character's index & 31 is the
# payload, index >= 32 means "more groups follow". The decoder is router/lib/orbo/clients.uc.
import csv
import hashlib
import re
import sys

ALPHABET = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_'
BUDGET = 60 * 1024

# (regex on the IEEE organisation name, display name). First match wins; order matters where
# names overlap (Cisco-Linksys before Cisco, Motorola Mobility before Lenovo).
RULES = [
    (r'^Apple, Inc', 'Apple'),
    (r'^Samsung Electronics|^SAMSUNG ELECTRO', 'Samsung'),
    (r'^HUAWEI TECHNOLOGIES|^Huawei Device|^Huawei Technologies', 'Huawei'),
    (r'^Honor Device', 'Honor'),
    (r'Xiaomi', 'Xiaomi'),
    (r'^Google, Inc|^Nest Labs', 'Google'),
    (r'^Amazon Technologies|^Blink by Amazon', 'Amazon'),
    (r'^Ring LLC', 'Ring'),
    (r'^eero inc', 'eero'),
    (r'^Microsoft', 'Microsoft'),
    (r'^Intel Corporat', 'Intel'),
    (r'^Dell Inc|^Dell Technologies', 'Dell'),
    (r'^HP Inc|^Hewlett Packard$', 'HP'),
    (r'^Motorola Mobility|^Motorola \(Wuhan\) Mobility', 'Motorola'),
    (r'Lenovo|^LCFC\(Hefei\)', 'Lenovo'),
    (r'^Sony ', 'Sony'),
    (r'^LG Electronics|^LG ELECTRONICS', 'LG'),
    (r'OPPO MOBILE', 'OPPO'),
    (r'^vivo Mobile', 'vivo'),
    (r'^OnePlus', 'OnePlus'),
    (r'^Realme', 'realme'),
    (r'^ASUSTek', 'ASUS'),
    (r'^Acer (Inc|Incorporated)', 'Acer'),
    (r'^Micro-Star|^MICRO-STAR', 'MSI'),
    (r'^Nintendo', 'Nintendo'),
    (r'^Valve Corporation', 'Valve'),
    (r'^Meta Platforms|^Oculus VR', 'Meta'),
    (r'^Roku', 'Roku'),
    (r'^Vizio', 'Vizio'),
    (r'HISENSE|Hisense', 'Hisense'),
    (r'^TCL King|^TCL Technoly|^Shenzhen TCL', 'TCL'),
    (r'Skyworth Digital|Skyworth Wireless', 'Skyworth'),
    (r'^TP Vision', 'Philips TV'),
    (r'^Panasonic', 'Panasonic'),
    (r'^SHARP Corporation|^SHARP CORPORATION', 'Sharp'),
    (r'^Sonos, Inc|^Sonos Inc|^SONOS Co', 'Sonos'),
    (r'^Bose Corporation', 'Bose'),
    (r'^Philips Lighting|^Signify', 'Signify'),
    (r'^IKEA of Sweden', 'IKEA'),
    (r'^Lumi United', 'Aqara'),
    (r'^Nanoleaf', 'Nanoleaf'),
    (r'^Tuya Smart', 'Tuya'),
    (r'^Espressif', 'Espressif'),
    (r'^Raspberry Pi', 'Raspberry Pi'),
    (r'^Synology', 'Synology'),
    (r'^QNAP', 'QNAP'),
    (r'Western Digital|WESTERN DIGITAL', 'Western Digital'),
    (r'^Seagate', 'Seagate'),
    (r'^Cisco-Linksys|Linksys', 'Linksys'),
    (r'^Belkin|^BELKIN', 'Belkin'),
    (r'^Cisco Meraki', 'Meraki'),
    (r'^Cisco Systems', 'Cisco'),
    (r'^TP-LINK|^TP-Link', 'TP-Link'),
    (r'^NETGEAR', 'Netgear'),
    (r'^D-Link|^D-LINK', 'D-Link'),
    (r'^Zyxel', 'Zyxel'),
    (r'^Ubiquiti', 'Ubiquiti'),
    # access points (#346): makers of dedicated APs, recognised as access points by the client list.
    (r'^Hewlett Packard Enterprise', 'HPE Aruba'),
    (r'^Ruckus Wireless', 'Ruckus'),
    (r'^EnGenius', 'EnGenius'),
    (r'^Cambium Networks', 'Cambium'),
    (r'^AVM Audiovisuelles|^AVM GmbH|^FRITZ! Technology', 'AVM'),
    (r'^Routerboard', 'MikroTik'),
    (r'^GL Technologies', 'GL.iNet'),
    (r'^Arcadyan', 'Arcadyan'),
    (r'^Sagemcom', 'Sagemcom'),
    (r'^Vantiva|^Technicolor', 'Vantiva'),
    (r'^Commscope|^CommScope', 'CommScope'),
    (r'^zte corporation', 'ZTE'),
    (r'^Nokia$|^Nokia Corporation|^Nokia Danmark', 'Nokia'),
    (r'^Brother (Industries|industries)', 'Brother'),
    (r'^CANON INC|^Canon ', 'Canon'),
    (r'^Seiko Epson', 'Epson'),
    (r'^XEROX|^Xerox Corporation', 'Xerox'),
    (r'^LEXMARK', 'Lexmark'),
    (r'^KYOCERA Document', 'Kyocera'),
    (r'^Beijing Roborock', 'Roborock'),
    (r'^iRobot', 'iRobot'),
    (r'^Dyson', 'Dyson'),
    (r'^Withings', 'Withings'),
    (r'^Netatmo', 'Netatmo'),
    (r'^Arlo Technology', 'Arlo'),
    (r'^Wyze', 'Wyze'),
    (r'Hikvision', 'Hikvision'),
    (r'^Hangzhou Ezviz', 'EZVIZ'),
    (r'DAHUA TECHNOLOGY|Dahua Technology', 'Dahua'),
    (r'^Reolink', 'Reolink'),
    (r'^Logitech', 'Logitech'),
    (r'^Razer', 'Razer'),
    (r'^NVIDIA', 'NVIDIA'),
    (r'^Garmin', 'Garmin'),
    (r'^Fitbit', 'Fitbit'),
    (r'Huami', 'Amazfit'),
    (r'^Polar Electro', 'Polar'),
    (r'^Suunto', 'Suunto'),
    (r'^GoPro', 'GoPro'),
    (r'DJI ', 'DJI'),
    (r'^Tesla', 'Tesla'),
    (r'^Peloton', 'Peloton'),
    (r'^Robert Bosch Smart Home|^BSH Hausger', 'Bosch'),
    (r'^Miele', 'Miele'),
    (r'^Nuki', 'Nuki'),
    (r'^ecobee', 'ecobee'),
    (r'^Framework Computer', 'Framework'),
    (r'^Fairphone', 'Fairphone'),
    # Wi-Fi and Ethernet modules: often all a laptop or gadget shows.
    (r'^Hon Hai|^HON HAI|^FOXCONN$', 'Foxconn'),
    (r'^Liteon|^LiteON', 'Lite-On'),
    (r'^AzureWave', 'AzureWave'),
    (r'^Murata Manufacturing', 'Murata'),
    (r'^Wistron', 'Wistron'),
    (r'^COMPAL INFORMATION|^Compal Electronics', 'Compal'),
    (r'^PEGATRON', 'Pegatron'),
    (r'^Chicony', 'Chicony'),
    (r'^REALTEK', 'Realtek'),
    (r'^MediaTek', 'MediaTek'),
    (r'^Qualcomm|^QUALCOMM', 'Qualcomm'),
    (r'^Broadcom', 'Broadcom'),
    (r'^Texas Instruments', 'Texas Instruments'),
    (r'^Silicon Laboratories', 'Silicon Labs'),
]


def varint(n):
    groups = [n & 31]
    n >>= 5
    while n:
        groups.append(n & 31)
        n >>= 5
    groups.reverse()
    return ''.join(ALPHABET[g | (32 if i < len(groups) - 1 else 0)] for i, g in enumerate(groups))


def main():
    if len(sys.argv) < 2:
        sys.exit('usage: gen-oui.py <oui.csv> [out.uc]')
    src = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else 'router/lib/orbo/oui.uc'

    raw = open(src, 'rb').read()
    digest = hashlib.sha256(raw).hexdigest()
    rules = [(re.compile(p), name) for p, name in RULES]
    vendors = {name: set() for _, name in RULES}
    total = 0

    for row in csv.reader(raw.decode('utf-8', 'replace').splitlines()):
        if len(row) < 3 or row[0] != 'MA-L' or not re.fullmatch(r'[0-9A-F]{6}', row[1]):
            continue
        total += 1
        org = row[2].strip()
        for rx, name in rules:
            if rx.search(org):
                vendors[name].add(int(row[1], 16))
                break

    lines, kept = [], 0
    for name in sorted(vendors, key=lambda n: (-len(vendors[n]), n)):
        prefixes = sorted(vendors[name])
        if not prefixes:
            continue
        assert '|' not in name and '"' not in name and '\\' not in name
        enc, prev = [], 0
        for p in prefixes:
            enc.append(varint(p - prev))
            prev = p
        lines.append(f'"{name}|{"".join(enc)}",')
        kept += len(prefixes)

    body = '\n'.join(lines)
    text = (
        '// Generated by scripts/gen-oui.py from the IEEE MA-L registry. Do not edit by hand.\n'
        f'// Source oui.csv sha256 {digest}: {total} prefixes, {kept} kept for {len(lines)} vendors.\n'
        '// SPDX-License-Identifier: Apache-2.0\n'
        "'use strict';\n\n"
        f'export default [\n{body}\n];\n'
    )
    size = len(text.encode())
    if size > BUDGET:
        sys.exit(f'gen-oui: {size} bytes, over the {BUDGET} byte budget; trim RULES')
    with open(out, 'w', encoding='utf-8') as f:
        f.write(text)
    print(f'{out}: {size} bytes, {kept} prefixes, {len(lines)} vendors')


if __name__ == '__main__':
    main()
