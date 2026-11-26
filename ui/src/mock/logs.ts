// logs (#62): the demo's system log (logd's `log read`). Stateless: one line every few seconds of
// demo time, picked from the Logs board's kinds of messages by a hash of its slot, so the log grows
// while the demo runs and reads the same after a reload.
import type { LogEntry } from '../api/types';
import { hash } from './clock';

/** Seconds between two demo log lines. */
export const STEP_S = 7;
/** logd's ring holds about this many lines on the demo router (Logs board: 1,862). */
export const RING = 1862;

// syslog priority = facility * 8 + level.
const KERN = 0,
  USER = 1,
  DAEMON = 3,
  CRON = 9;
const ERR = 3,
  WARNING = 4,
  NOTICE = 5,
  INFO = 6;

const MACS = [
  'd4:3a:2c:6e:55:18',
  '3c:22:fb:90:11:ae',
  '8c:79:f5:1a:22:41',
  'a4:83:e7:5b:0c:19',
  '60:d2:62:7a:13:c4',
];

type Tpl = (n: number) => [number, number, string];
const TEMPLATES: [weight: number, Tpl][] = [
  [
    6,
    (n) => [
      DAEMON,
      INFO,
      `dnsmasq-dhcp[1873]: DHCPREQUEST(br-lan) 192.168.1.${40 + (n % 30)} ${MACS[n % MACS.length]}`,
    ],
  ],
  [
    6,
    (n) => [
      DAEMON,
      INFO,
      `dnsmasq-dhcp[1873]: DHCPACK(br-lan) 192.168.1.${40 + (n % 30)} ${MACS[n % MACS.length]}`,
    ],
  ],
  [5, (n) => [DAEMON, INFO, `hostapd: phy1-ap0: AP-STA-CONNECTED ${MACS[n % MACS.length]} auth_alg=sae`]],
  [4, (n) => [DAEMON, INFO, `hostapd: phy1-ap0: AP-STA-DISCONNECTED ${MACS[n % MACS.length]}`]],
  [3, (n) => [DAEMON, NOTICE, `netifd: wan (2711): udhcpc: sending renew to server 84.12.48.${1 + (n % 3)}`]],
  [
    3,
    (n) => [
      KERN,
      WARNING,
      `kernel: [${1052402 + n}.118302] drop wan in: IN=wan SRC=45.9.20.${n % 250} DST=84.12.53.201 PROTO=TCP SPT=${40000 + (n % 9000)} DPT=23`,
    ],
  ],
  [2, () => [DAEMON, WARNING, 'dnsmasq[1873]: possible DNS-rebind attack detected: printer.example-iot.net']],
  [
    1,
    () => [
      DAEMON,
      ERR,
      'https-dns-proxy[1911]: connection to dns.quad9.net timed out after 5000 ms, using 1.1.1.1',
    ],
  ],
  [
    4,
    (n) => [
      CRON,
      INFO,
      `crond[1402]: USER root pid ${30000 + (n % 5000)} cmd /usr/libexec/orbo-traffic sample`,
    ],
  ],
  [
    2,
    () => [
      DAEMON,
      NOTICE,
      'mwan3track[2490]: Check (ping) success for target "1.1.1.1" on interface wan (wan)',
    ],
  ],
  [2, () => [DAEMON, INFO, 'firewall: Reloading firewall due to ifupdate of wan (wan)']],
  [1, () => [USER, INFO, 'orbo: traffic counters for 25 devices saved']],
];
const TOTAL = TEMPLATES.reduce((a, [w]) => a + w, 0);

function lineAt(slot: number, seed: number): LogEntry {
  const h = hash(`log:${slot}`, seed);
  let pick = h % TOTAL;
  let tpl = TEMPLATES[0]![1];
  for (const [w, f] of TEMPLATES) {
    if (pick < w) {
      tpl = f;
      break;
    }
    pick -= w;
  }
  const [facility, level, msg] = tpl(h >>> 8);
  return {
    id: slot,
    time: slot * STEP_S * 1000,
    priority: facility * 8 + level,
    source: facility === KERN ? 'kernel' : 'syslog',
    msg,
  };
}

/** The last `lines` (default all) of the ring at `now` (ms), oldest first. */
export function read(now: number, seed: number, lines?: number): LogEntry[] {
  const last = Math.floor(now / 1000 / STEP_S);
  const n = Math.min(RING, lines && lines > 0 ? lines : RING);
  const out: LogEntry[] = [];
  for (let s = last - n + 1; s <= last; s++) out.push(lineAt(s, seed));
  return out;
}
