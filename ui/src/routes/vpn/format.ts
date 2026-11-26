// VPN screen (#52): plain-language text from `orbo.vpn status`, the device file, the UCI excerpt.
import type { VpnPeer, VpnStatus } from '$api';
import { t } from '$i18n';

/** The headline sentence about the home server. */
export function headline(s: VpnStatus): string {
  const srv = s.server;
  if (!srv) return t('vpn.head.none');
  if (!srv.enabled) return t('vpn.head.off');
  const on = s.peers.filter((p) => p.enabled && p.connected);
  if (on.length === 1) return t('vpn.head.one', { name: on[0]!.name });
  if (on.length > 1) return t('vpn.head.many', { n: on.length });
  return t('vpn.head.idle');
}

/** "1 min ago", "3 days ago"; `never` without a handshake. */
export function ago(ts: number | undefined, now: number): string {
  if (!ts) return t('vpn.ago.never');
  const s = Math.max(0, Math.floor(now / 1000) - ts);
  if (s < 60) return t('vpn.ago.now');
  if (s < 3600) return t('vpn.ago.min', { n: Math.floor(s / 60) });
  const h = Math.floor(s / 3600);
  if (h < 24) return t(h === 1 ? 'vpn.ago.hour' : 'vpn.ago.hours', { n: h });
  const d = Math.floor(h / 24);
  return t(d === 1 ? 'vpn.ago.day' : 'vpn.ago.days', { n: d });
}

/** "120 MB" (decimal units, as the design); "—" for nothing yet. */
export function bytes(n: number): string {
  if (!n) return '—';
  const units = ['vpn.bytes.b', 'vpn.bytes.kb', 'vpn.bytes.mb', 'vpn.bytes.gb', 'vpn.bytes.tb'] as const;
  let i = 0;
  let v = n;
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000;
    i++;
  }
  return t(units[i]!, { n: v >= 100 || i === 0 ? Math.round(v) : Math.round(v * 10) / 10 });
}

export const peerData = (p: VpnPeer) => bytes(p.rx_bytes + p.tx_bytes);

/** "Endpoint:port" peers dial: the DDNS name, else the WAN address. */
export function endpointOf(s: VpnStatus): string | null {
  const srv = s.server;
  const host = srv?.endpoint ?? srv?.wan_address;
  if (!srv || !host) return null;
  return `${host.includes(':') ? `[${host}]` : host}:${srv.port}`;
}

/** The config with its private key replaced by dots, for the on-screen preview. */
export const maskKey = (config: string) =>
  config.replace(/^(PrivateKey\s*=\s*)\S+/m, (_, k: string) => `${k}${'•'.repeat(28)}`);

/**
 * File name for the device config. WireGuard apps name the tunnel after the file, and Android
 * accepts only `[A-Za-z0-9_=+.-]{1,15}`: "Sam's tablet" → "Sams-tablet.conf".
 */
export function confName(name: string): string {
  const base = name
    .normalize('NFKD')
    .replace(/\s+/g, '-')
    .replace(/[^A-Za-z0-9_=+.-]/g, '')
    .replace(/-+/g, '-')
    .replace(/^[-.]+|[-.]+$/g, '')
    .slice(0, 15)
    .replace(/[-.]+$/, '');
  return `${base || 'orbo-home'}.conf`;
}

const q = (v: string) => (v.includes("'") ? `"${v}"` : `'${v}'`);

/** What Orbo keeps in /etc/config/network for the server, from the status (keys hidden, never read). */
export function uciExcerpt(s: VpnStatus): string {
  const srv = s.server;
  if (!srv) return '';
  const mask = srv.subnet.split('/')[1] ?? '24';
  const lines = [
    `config interface ${q(srv.interface)}`,
    `\toption proto 'wireguard'`,
    `\toption private_key '(hidden)'`,
    `\toption listen_port ${q(String(srv.port))}`,
    `\tlist addresses ${q(`${srv.address}/${mask}`)}`,
    ...(srv.enabled ? [] : [`\toption disabled '1'`]),
  ];
  for (const p of s.peers)
    lines.push(
      '',
      `config wireguard_${srv.interface} ${q(p.id)}`,
      `\toption description ${q(p.name)}`,
      `\toption public_key ${q(p.public_key)}`,
      `\tlist allowed_ips ${q(`${p.address}/32`)}`,
      ...(p.enabled ? [] : [`\toption disabled '1'`]),
    );
  return lines.join('\n');
}

/** Field error text from an `orbo.vpn` field code. */
export function fieldError(field: string, code: string | undefined): string | undefined {
  if (!code) return undefined;
  if (field === 'subnet' && code === 'not-allowed') return t('vpn.error.subnet');
  if (field === 'endpoint' && code === 'required') return t('vpn.error.noEndpoint');
  if (field === 'server' && code === 'too-many') return t('vpn.error.full');
  if (field === 'port' && code === 'out-of-range') return t('vpn.error.port');
  const k = `vpn.error.${code}`;
  const s = t(k);
  return s === k ? t('vpn.error.bad-value') : s;
}
