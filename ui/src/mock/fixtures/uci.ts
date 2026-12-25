// /etc/config of the demo router, as `uci get` returns it. Matches the "Advanced details" blocks on
// the Internet, LAN, Wi-Fi, Firewall, Settings and Client boards.
import type { UciConfig, UciSection, UciValue } from '../../api/types';
import { hash } from '../clock';
import { CLIENTS } from './clients';

type Values = Record<string, UciValue>;
type Def = [type: string, name: string | null, values: Values];

/** Name rpcd gives anonymous sections: "cfg" + index + a hash of the type, 6 hex digits. */
export function anonName(type: string, index: number): string {
  return (
    'cfg' + (index & 0xff).toString(16).padStart(2, '0') + (hash(type) & 0xffff).toString(16).padStart(4, '0')
  );
}

function config(defs: Def[]): UciConfig {
  const out: UciConfig = {};
  defs.forEach(([type, name, values], i) => {
    const n = name ?? anonName(type, i);
    const s: UciSection = { '.anonymous': name === null, '.type': type, '.name': n, '.index': i };
    out[n] = Object.assign(s, values);
  });
  return out;
}

export const WIFI_PASSWORD = 'maple-harbor-7319';
export const GUEST_PASSWORD = 'sunny-guest-2026';
export const IOT_PASSWORD = 'quiet-otter-5582';

// vpn (#54): the VPN board. Home server wg0 (10.8.0.0/24) with Sam's phone (full tunnel) and the
// travel laptop (home network only); "Office VPN" client, off, with the work laptop and its kill
// switch. Keys are placeholders: the mock never needs a real one.
const DEMO_KEY = 'demo-placeholder-not-a-key';
const VPN_NETWORK: Def[] = [
  [
    'interface',
    'wg0',
    { proto: 'wireguard', private_key: DEMO_KEY, listen_port: '51820', addresses: ['10.8.0.1/24'] },
  ],
  [
    'wireguard_wg0',
    'orbo_peer_1',
    {
      description: "Sam's phone",
      public_key: 'Sm9yYm9EZW1vU2Ftc1Bob25lUHVibGljS2V5MDAwMDA=',
      allowed_ips: ['10.8.0.2/32'],
    },
  ],
  [
    'wireguard_wg0',
    'orbo_peer_2',
    {
      description: 'Travel laptop',
      public_key: 'T3Jib0RlbW9UcmF2ZWxMYXB0b3BQdWJsaWNLZXkwMDA=',
      allowed_ips: ['10.8.0.3/32'],
    },
  ],
  [
    'interface',
    'orbo_vpnc1',
    {
      proto: 'wireguard',
      private_key: DEMO_KEY,
      addresses: ['10.66.0.7/32'],
      nohostroute: '1',
      disabled: '1',
    },
  ],
  [
    'wireguard_orbo_vpnc1',
    'orbo_vpnc1_peer1',
    {
      description: 'Office VPN',
      public_key: 'T2ZmaWNlVlBOU2VydmVyUHVibGljS2V5RGVtbzAwMDA=',
      endpoint_host: 'vpn.office.example',
      endpoint_port: '51820',
      allowed_ips: ['0.0.0.0/0', '::/0'],
      persistent_keepalive: '25',
      route_allowed_ips: '0',
    },
  ],
  ['route', 'orbo_vpnc1_route', { interface: 'orbo_vpnc1', target: '0.0.0.0/0', table: '1001' }],
];
const WORK_LAPTOP = CLIENTS.find((c) => c.name === 'Work laptop')!;
const VPN_DHCP: Def[] = [['host', 'orbo_pin_f018984c9e10', { mac: WORK_LAPTOP.mac, ip: WORK_LAPTOP.ip }]];
const VPN_FIREWALL: Def[] = [
  [
    'zone',
    'orbo_vpn',
    { name: 'vpn', network: ['wg0'], input: 'ACCEPT', output: 'ACCEPT', forward: 'REJECT' },
  ],
  ['forwarding', 'orbo_vpn_lan', { src: 'vpn', dest: 'lan' }],
  ['forwarding', 'orbo_vpn_wan', { src: 'vpn', dest: 'wan' }],
  [
    'rule',
    'orbo_vpn_in',
    { name: 'Allow-Orbo-VPN', src: 'wan', proto: 'udp', dest_port: '51820', target: 'ACCEPT' },
  ],
  [
    'rule',
    'orbo_lanonly_orbo_peer_2',
    {
      name: 'Orbo VPN home only: Travel laptop',
      src: 'vpn',
      src_ip: '10.8.0.3',
      dest: 'wan',
      target: 'REJECT',
    },
  ],
  [
    'zone',
    'orbo_vpnc',
    {
      name: 'vpnc',
      network: ['orbo_vpnc1'],
      input: 'REJECT',
      output: 'ACCEPT',
      forward: 'REJECT',
      masq: '1',
      mtu_fix: '1',
    },
  ],
  ['forwarding', 'orbo_vpnc_lan', { src: 'lan', dest: 'vpnc' }],
];
const VPN_ORBO: Def[] = [
  ['vpn', 'vpn_server', { endpoint: 'orbo-home.duckdns.org' }],
  ['vpn_client', 'orbo_vpnc1', { name: 'Office VPN', device: [`${WORK_LAPTOP.mac},${WORK_LAPTOP.ip},1`] }],
];

const network: Def[] = [
  ['interface', 'loopback', { device: 'lo', proto: 'static', ipaddr: '127.0.0.1', netmask: '255.0.0.0' }],
  ['globals', 'globals', { ula_prefix: 'fd3c:8a21:6b0e::/48', packet_steering: '1' }],
  ['device', null, { name: 'br-lan', type: 'bridge', ports: ['lan2', 'lan3', 'lan4', 'lan5'] }],
  ['bridge-vlan', null, { device: 'br-lan', vlan: '1', ports: ['lan2:u*', 'lan3:u*'] }],
  ['bridge-vlan', null, { device: 'br-lan', vlan: '30', ports: ['lan4:u*'] }],
  ['bridge-vlan', null, { device: 'br-lan', vlan: '40', ports: ['lan5:u*'] }],
  ['interface', 'lan', { device: 'br-lan.1', proto: 'static', ipaddr: '192.168.1.1/24', ip6assign: '64' }],
  ['interface', 'iot', { device: 'br-lan.30', proto: 'static', ipaddr: '192.168.30.1/24' }],
  ['interface', 'guest', { device: 'br-lan.40', proto: 'static', ipaddr: '192.168.40.1/24' }],
  ['interface', 'wan', { device: 'wan', proto: 'dhcp', metric: '10' }],
  ['interface', 'wan2', { device: 'lan1', proto: 'dhcp', metric: '20' }],
  ['interface', 'wan6', { device: '@wan', proto: 'dhcpv6', reqaddress: 'try', reqprefix: 'auto' }],
  ...VPN_NETWORK,
];

const wireless: Def[] = [
  [
    'wifi-device',
    'radio0',
    {
      type: 'mac80211',
      path: 'platform/soc/18000000.wifi',
      band: '2g',
      channel: '6',
      htmode: 'HE20',
      txpower: '22',
      country: 'FR',
      cell_density: '0',
    },
  ],
  [
    'wifi-device',
    'radio1',
    {
      type: 'mac80211',
      path: 'platform/soc/18000000.wifi+1',
      band: '5g',
      channel: '44',
      htmode: 'HE80',
      country: 'FR',
      cell_density: '0',
    },
  ],
  [
    'wifi-device',
    'radio2',
    {
      type: 'mac80211',
      path: 'platform/soc/18000000.wifi+2',
      band: '6g',
      channel: '37',
      htmode: 'HE160',
      country: 'FR',
      cell_density: '0',
    },
  ],
  [
    'wifi-iface',
    'home_2g',
    {
      device: 'radio0',
      mode: 'ap',
      ssid: 'Orbo-Home',
      network: 'lan',
      encryption: 'sae-mixed',
      key: WIFI_PASSWORD,
    },
  ],
  [
    'wifi-iface',
    'home_5g',
    {
      device: 'radio1',
      mode: 'ap',
      ssid: 'Orbo-Home',
      network: 'lan',
      encryption: 'sae-mixed',
      key: WIFI_PASSWORD,
    },
  ],
  [
    'wifi-iface',
    'home_6g',
    {
      device: 'radio2',
      mode: 'ap',
      ssid: 'Orbo-Home',
      network: 'lan',
      encryption: 'sae',
      key: WIFI_PASSWORD,
    },
  ],
  [
    'wifi-iface',
    'guest_2g',
    {
      device: 'radio0',
      mode: 'ap',
      ssid: 'Orbo-Guest',
      network: 'guest',
      encryption: 'sae-mixed',
      key: GUEST_PASSWORD,
      isolate: '1',
    },
  ],
  [
    'wifi-iface',
    'guest_5g',
    {
      device: 'radio1',
      mode: 'ap',
      ssid: 'Orbo-Guest',
      network: 'guest',
      encryption: 'sae-mixed',
      key: GUEST_PASSWORD,
      isolate: '1',
    },
  ],
  [
    'wifi-iface',
    'iot_2g',
    {
      device: 'radio0',
      mode: 'ap',
      ssid: 'Orbo-IoT',
      network: 'iot',
      encryption: 'psk2',
      key: IOT_PASSWORD,
      isolate: '1',
    },
  ],
];

/** Fixed addresses (LAN board "Static leases"; Kids iPad is `kids_ipad` on the Client board). */
const HOSTS: [section: string | null, name: string, mac: string, ip: string][] = [
  [null, 'nas', '00:11:32:8E:4F:02', '192.168.1.10'],
  [null, 'desk-pc', 'A4:BB:6D:21:9C:03', '192.168.1.15'],
  ['kids_ipad', 'Kids-iPad', '3C:22:FB:90:11:AE', '192.168.1.57'],
  [null, 'hue-hub', 'EC:B5:FA:0C:44:91', '192.168.30.5'],
];

const dhcp: Def[] = [
  [
    'dnsmasq',
    null,
    {
      domainneeded: '1',
      localise_queries: '1',
      rebind_protection: '1',
      rebind_localhost: '1',
      local: '/home.lan/',
      domain: 'home.lan',
      expandhosts: '1',
      cachesize: '1000',
      authoritative: '1',
      readethers: '1',
      leasefile: '/tmp/dhcp.leases',
      localservice: '1',
      noresolv: '1',
      server: ['127.0.0.1#5053', '127.0.0.1#5054'],
      // dns (#56): blocklists and the query log (DNS board).
      serversfile: `/tmp/dnsmasq.${anonName('dnsmasq', 0)}.d/.orbo-blocklist.servers`,
      logqueries: '1',
      logfacility: '/tmp/orbo-dns-query.log',
    },
  ],
  [
    'dhcp',
    'lan',
    { interface: 'lan', start: '100', limit: '151', leasetime: '12h', dhcpv4: 'server', ra: 'server' },
  ],
  ['dhcp', 'iot', { interface: 'iot', start: '10', limit: '90', leasetime: '12h', dhcpv4: 'server' }],
  ['dhcp', 'guest', { interface: 'guest', start: '100', limit: '50', leasetime: '2h', dhcpv4: 'server' }],
  ['dhcp', 'wan', { interface: 'wan', ignore: '1' }],
  [
    'odhcpd',
    'odhcpd',
    { maindhcp: '0', leasefile: '/tmp/hosts/odhcpd', leasetrigger: '/usr/sbin/odhcpd-update' },
  ],
  ...HOSTS.map(([section, name, mac, ip]): Def => ['host', section, { name, mac, ip }]),
  ...VPN_DHCP,
  // local names (#361): one made on the DNS screen, one in LuCI
  ['domain', 'orbo_name_printer', { name: 'printer', ip: '192.168.1.20' }],
  ['cname', null, { cname: 'photos.home.lan', target: 'nas.home.lan' }],
];

const kids = CLIENTS.filter((c) => c.name === 'Kids iPad' || c.name === 'Kids laptop').map((c) => c.mac);
const zone = (name: string, networks: string[], extra: Values = {}): Def => [
  'zone',
  null,
  { name, network: networks, input: 'REJECT', output: 'ACCEPT', forward: 'REJECT', ...extra },
];
const fwd = (src: string, dest: string): Def => ['forwarding', null, { src, dest }];
const rule = (values: Values): Def => ['rule', null, values];

const firewall: Def[] = [
  [
    'defaults',
    null,
    { syn_flood: '1', input: 'REJECT', output: 'ACCEPT', forward: 'REJECT', flow_offloading: '1' },
  ],
  zone('lan', ['lan'], { input: 'ACCEPT', forward: 'ACCEPT' }),
  zone('guest', ['guest']),
  zone('iot', ['iot']),
  zone('wan', ['wan', 'wan2', 'wan6'], { masq: '1', mtu_fix: '1' }),
  fwd('lan', 'wan'),
  fwd('lan', 'iot'),
  fwd('guest', 'wan'),
  fwd('iot', 'wan'),
  rule({
    name: 'Allow-DHCP-Renew',
    src: 'wan',
    proto: 'udp',
    dest_port: '68',
    target: 'ACCEPT',
    family: 'ipv4',
  }),
  rule({
    name: 'Allow-Ping',
    src: 'wan',
    proto: 'icmp',
    icmp_type: 'echo-request',
    family: 'ipv4',
    target: 'ACCEPT',
  }),
  rule({ name: 'Allow-IGMP', src: 'wan', proto: 'igmp', family: 'ipv4', target: 'ACCEPT' }),
  rule({
    name: 'Allow-DHCPv6',
    src: 'wan',
    proto: 'udp',
    dest_port: '546',
    family: 'ipv6',
    target: 'ACCEPT',
  }),
  rule({ name: 'Allow-ICMPv6-Input', src: 'wan', proto: 'icmp', family: 'ipv6', target: 'ACCEPT' }),
  rule({ name: 'Guest-DNS-DHCP', src: 'guest', proto: ['tcp', 'udp'], dest_port: '53 67', target: 'ACCEPT' }),
  rule({ name: 'IoT-DNS-DHCP', src: 'iot', proto: ['tcp', 'udp'], dest_port: '53 67', target: 'ACCEPT' }),
  rule({
    name: 'Kids school nights',
    src: 'lan',
    dest: 'wan',
    src_mac: kids,
    weekdays: 'Sun Mon Tue Wed Thu',
    start_time: '21:00:00',
    stop_time: '07:00:00',
    target: 'REJECT',
  }),
  rule({
    name: 'Kids weekend nights',
    src: 'lan',
    dest: 'wan',
    src_mac: kids,
    weekdays: 'Fri Sat',
    start_time: '23:00:00',
    stop_time: '08:00:00',
    target: 'REJECT',
  }),
  rule({ name: 'Block Old tablet', src: 'lan', dest: 'wan', src_mac: '60:D2:62:7A:13:C4', target: 'REJECT' }),
  [
    'redirect',
    null,
    {
      name: 'Minecraft server',
      src: 'wan',
      proto: 'tcp',
      src_dport: '25565',
      dest: 'lan',
      dest_ip: '192.168.1.15',
      dest_port: '25565',
      target: 'DNAT',
    },
  ],
  [
    'redirect',
    null,
    {
      name: 'NAS photos',
      src: 'wan',
      proto: 'tcp',
      src_dport: '443',
      dest: 'lan',
      dest_ip: '192.168.1.10',
      dest_port: '5001',
      target: 'DNAT',
    },
  ],
  [
    'redirect',
    null,
    {
      name: 'Old camera',
      src: 'wan',
      proto: 'tcp',
      src_dport: '8080',
      dest: 'lan',
      dest_ip: '192.168.1.90',
      dest_port: '80',
      target: 'DNAT',
      enabled: '0',
    },
  ],
  ...VPN_FIREWALL,
];

const system: Def[] = [
  [
    'system',
    null,
    {
      hostname: 'orbo-home',
      zonename: 'Europe/Paris',
      timezone: 'CET-1CEST,M3.5.0,M10.5.0/3',
      log_size: '128',
      ttylogin: '0',
      urandom_seed: '0',
    },
  ],
  [
    'timeserver',
    'ntp',
    {
      enabled: '1',
      enable_server: '0',
      server: [
        '0.openwrt.pool.ntp.org',
        '1.openwrt.pool.ntp.org',
        '2.openwrt.pool.ntp.org',
        '3.openwrt.pool.ntp.org',
      ],
    },
  ],
];

const track = {
  track_ip: ['1.1.1.1', '9.9.9.9'],
  family: 'ipv4',
  reliability: '1',
  interval: '5',
  down: '3',
  up: '3',
};
const mwan3: Def[] = [
  ['globals', 'globals', { mmx_mask: '0x3F00' }],
  ['interface', 'wan', { enabled: '1', ...track }],
  ['interface', 'wan2', { enabled: '1', ...track }],
  ['member', 'wan_m1_w3', { interface: 'wan', metric: '1', weight: '3' }],
  ['member', 'wan2_m2_w3', { interface: 'wan2', metric: '2', weight: '3' }],
  ['member', 'wan_m1_w1', { interface: 'wan', metric: '1', weight: '1' }],
  ['member', 'wan2_m1_w1', { interface: 'wan2', metric: '1', weight: '1' }],
  ['policy', 'failover', { use_member: ['wan_m1_w3', 'wan2_m2_w3'], last_resort: 'default' }],
  ['policy', 'balanced', { use_member: ['wan_m1_w1', 'wan2_m1_w1'], last_resort: 'default' }],
  ['rule', 'default_rule_v4', { dest_ip: '0.0.0.0/0', use_policy: 'failover', family: 'ipv4' }],
];

// v0.2 First run: Orbo's own settings (W7 "Advanced details") and the uplink names.
const orbo: Def[] = [
  ['orbo', 'main', { configured: '1', update_check: '0', theme: 'system' }],
  ['uplink', 'wan', { name: 'Fiber' }],
  ['uplink', 'wan2', { name: 'Cable' }],
  // dns (#56): DNS board, filtering on with two lists and three allowed domains.
  [
    'dns',
    'dns',
    {
      filtering: '1',
      schedule: 'daily',
      update_at: '00:12',
      max_domains: '300000',
      max_list_bytes: '20971520',
      allow: ['links.newsletter-mail.com', 'cdn.shop-checkout.net', 'login.tv-streaming.example'],
    },
  ],
  [
    'dns_list',
    'dnsl_oisd_basic',
    { name: 'OISD basic', url: 'https://small.oisd.nl/domainswild', enabled: '1' },
  ],
  [
    'dns_list',
    'dnsl_smart_tv_trackers',
    {
      name: 'Smart TV trackers',
      url: 'https://raw.githubusercontent.com/Perflyst/PiHoleBlocklist/master/SmartTV.txt',
      enabled: '1',
    },
  ],
  ...VPN_ORBO,
];

// dns (#56): Orbo's DNS-over-HTTPS instances, Quad9 then Cloudflare (DNS board "Upstream DNS").
const httpsDnsProxy: Def[] = [
  ['main', 'config', { dnsmasq_config_update: '-', force_dns: '0', heartbeat_domain: '-' }],
  [
    'https-dns-proxy',
    'orbo_doh1',
    {
      resolver_url: 'https://dns.quad9.net/dns-query',
      bootstrap_dns: '9.9.9.9,149.112.112.112',
      listen_addr: '127.0.0.1',
      listen_port: '5053',
    },
  ],
  [
    'https-dns-proxy',
    'orbo_doh2',
    {
      resolver_url: 'https://cloudflare-dns.com/dns-query',
      bootstrap_dns: '1.1.1.1,1.0.0.1',
      listen_addr: '127.0.0.1',
      listen_port: '5054',
    },
  ],
];

// parental (#58): the Parental board, "Pause kids: 2 devices · next pause 21:00". Old tablet is
// paused on its own (Devices table, "Paused").
// upnp (#51): /etc/config/upnpd as miniupnpd-nftables ships it, turned on (Firewall board).
const upnpd: Def[] = [
  [
    'upnpd',
    'config',
    {
      enabled: '1',
      enable_natpmp: '1',
      enable_upnp: '1',
      secure_mode: '1',
      log_output: '0',
      download: '1024',
      upload: '512',
      internal_iface: 'lan',
      port: '5000',
      upnp_lease_file: '/var/run/miniupnpd.leases',
      igdv1: '1',
    },
  ],
  [
    'perm_rule',
    null,
    {
      action: 'allow',
      ext_ports: '1024-65535',
      int_addr: '0.0.0.0/0',
      int_ports: '1024-65535',
      comment: 'Allow high ports',
    },
  ],
  [
    'perm_rule',
    null,
    {
      action: 'deny',
      ext_ports: '0-65535',
      int_addr: '0.0.0.0/0',
      int_ports: '0-65535',
      comment: 'Default deny',
    },
  ],
];
export const upnpdConfig = (): UciConfig => config(upnpd);

// storage (#77): /etc/config/ksmbd as ksmbd-server ships it, plus the Photos drive shared
// read-write; /etc/config/minidlna as minidlna ships it (added when the demo installs it).
const ksmbdGlobals: Def = ['globals', null, { workgroup: 'WORKGROUP', description: 'Ksmbd on OpenWrt' }];
const ksmbd: Def[] = [
  ksmbdGlobals,
  [
    'share',
    'orbo_Photos',
    {
      name: 'Photos',
      path: '/mnt/sda1',
      read_only: 'no',
      guest_ok: 'yes',
      force_root: '1',
      create_mask: '0666',
      dir_mask: '0777',
      browseable: 'yes',
    },
  ],
];
const minidlna: Def[] = [
  [
    'minidlna',
    'config',
    {
      enabled: '0',
      db_dir: '/var/run/minidlna',
      log_dir: '/var/log',
      inotify: '1',
      port: '8200',
      interface: 'br-lan',
      friendly_name: 'OpenWrt DLNA Server',
      notify_interval: '900',
      serial: '12345678',
      model_number: '1',
      root_container: '.',
      media_dir: ['/mnt'],
      album_art_names:
        'Cover.jpg/cover.jpg/AlbumArtSmall.jpg/albumartsmall.jpg/AlbumArt.jpg/albumart.jpg/Album.jpg/album.jpg/Folder.jpg/folder.jpg/Thumb.jpg/thumb.jpg',
    },
  ],
];
/** What ksmbd-server installs (no share yet). */
export const ksmbdConfig = (): UciConfig => config([ksmbdGlobals]);
export const minidlnaConfig = (): UciConfig => config(minidlna);

const orbo_parental: Def[] = [
  ['group', 'kids', { name: 'Kids', mac: kids, enabled: '1', filter: 'adult', paused: '0' }],
  [
    'schedule',
    'kids_school',
    {
      group: 'kids',
      name: 'School nights',
      enabled: '1',
      day: ['sun', 'mon', 'tue', 'wed', 'thu'],
      start: '21:00',
      stop: '07:00',
    },
  ],
  [
    'schedule',
    'kids_weekend',
    { group: 'kids', name: 'Weekends', enabled: '1', day: ['fri', 'sat'], start: '23:00', stop: '08:00' },
  ],
  ['device', 'dev_60d2627a13c4', { mac: '60:D2:62:7A:13:C4', name: 'Old tablet', paused: '1' }],
];

// internet (#42): /etc/config/ddns as ddns-scripts installs it (a disabled sample service).
const ddns: Def[] = [
  ['ddns', 'global', { ddns_dateformat: '%F %R', ddns_loglines: '250', upd_privateip: '0' }],
  [
    'service',
    'myddns_ipv4',
    {
      service_name: 'dyn.com',
      lookup_host: 'yourhost.example.com',
      domain: 'yourhost.example.com',
      username: 'your_username',
      password: 'your_password',
      interface: 'wan',
      ip_source: 'network',
      ip_network: 'wan',
    },
  ],
];

// qos (#60): /etc/config/sqm, one queue per line (QoS board: Fiber 900/300, Cable 285/28).
const sqmQueue = {
  qdisc: 'cake',
  script: 'piece_of_cake.qos',
  linklayer: 'ethernet',
  overhead: '44',
  verbosity: '5',
};
const sqm: Def[] = [
  ['queue', 'wan', { enabled: '1', interface: 'wan', download: '900000', upload: '300000', ...sqmQueue }],
  ['queue', 'wan2', { enabled: '1', interface: 'lan1', download: '285000', upload: '28000', ...sqmQueue }],
];

/** The `ddns` config ddns-scripts brings along, added when the demo installs it. */
export const ddnsConfig = (): UciConfig => config(ddns);

/** Every config the demo knows. `uci get` on anything else is `not-found`. */
export function initialConfigs(): Record<string, UciConfig> {
  return {
    network: config(network),
    wireless: config(wireless),
    dhcp: config(dhcp),
    firewall: config(firewall),
    system: config(system),
    mwan3: config(mwan3),
    orbo: config(orbo),
    'https-dns-proxy': config(httpsDnsProxy), // dns (#56)
    orbo_parental: config(orbo_parental), // parental (#58)
    sqm: config(sqm), // qos (#60)
    upnpd: config(upnpd), // upnp (#51)
    ksmbd: config(ksmbd), // storage (#77)
  };
}
