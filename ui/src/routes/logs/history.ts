// Change history (#399): an entry of `orbo.history` in plain words. Pure, no runes.
import type { HistoryChange, HistoryEntry, UciValue } from '$api';
import { t, type MessageKey } from '$i18n';

const HIDDEN = '(hidden)';

/** Options with a plain name; the others show as they are written in /etc/config. */
const OPTIONS = [
  'ssid',
  'key',
  'password',
  'username',
  'channel',
  'htmode',
  'txpower',
  'encryption',
  'enable',
  'enabled',
  'disabled',
  'ipaddr',
  'gateway',
  'dns',
  'proto',
  'hostname',
  'leasetime',
  'dest_port',
  'src_dport',
  'dest_ip',
  'target',
  'zonename',
  'download',
  'upload',
];
const SWITCH = new Set(['enable', 'enabled', 'disabled']);

/** "Wi-Fi" for wireless; a config without a plain name shows its file name. */
export function area(config: string): string {
  const key = `history.area.${config}` as MessageKey;
  const s = t(key);
  return s === key ? config : s;
}

/** What the entry is called: its labels, as given when the changes were staged. */
export function titleOf(e: HistoryEntry): string {
  if (e.source === 'outside') return t('history.outside');
  return e.labels?.join(', ') || t('history.untitled');
}

const join = (v: UciValue) => (Array.isArray(v) ? v.join(', ') : v);

function show(option: string, v: UciValue): string {
  if (v === HIDDEN) return t('history.hidden');
  if (SWITCH.has(option) && (v === '1' || v === '0')) return t(v === '1' ? 'history.on' : 'history.off');
  return join(v);
}

/** The section, for people: the name of a rule, a Wi-Fi network, else the section's own name. */
function sectionName(c: HistoryChange): string {
  if (c.name) return c.name;
  const named = c.values?.name ?? c.values?.ssid;
  if (named && named !== HIDDEN) return join(named);
  return (c.anonymous ? c.type : c.section) ?? '';
}

/** "Wi-Fi · radio1 · channel: 36 → 44" */
export function line(c: HistoryChange): string {
  const where = [area(c.config), ...(c.change === 'moved' ? [] : [sectionName(c)])].join(' · ');
  if (c.change === 'moved') return `${where} · ${t('history.line.moved')}`;
  if (!c.option)
    return t(c.change === 'added' ? 'history.line.added' : 'history.line.removed', { what: where });
  const name = OPTIONS.includes(c.option) ? t(`history.opt.${c.option}`) : c.option;
  const what = `${where} · ${name}`;
  const { before, after } = c;
  if (before === after) return t('history.line.changed', { what }); // both hidden, or both too long to keep
  if (before === undefined) return t('history.line.add', { what, after: show(c.option, after!) });
  if (after === undefined) return t('history.line.unset', { what, before: show(c.option, before) });
  return t('history.line.set', { what, before: show(c.option, before), after: show(c.option, after) });
}

const quote = (v: UciValue) => (Array.isArray(v) ? v.map((x) => `'${x}'`).join(' ') : `'${v}'`);

/** The UCI detail: `- wireless.radio1.channel='36'` / `+ wireless.radio1.channel='44'`. */
export function uci(c: HistoryChange): string[] {
  if (c.change === 'moved') return [`~ ${c.config}`];
  const path = `${c.config}.${c.section}`;
  if (c.option) {
    const p = `${path}.${c.option}`;
    const out: string[] = [];
    if (c.before !== undefined) out.push(`- ${p}=${quote(c.before)}`);
    if (c.after !== undefined) out.push(`+ ${p}=${quote(c.after)}`);
    return out.length ? out : [`~ ${p}`];
  }
  const sign = c.change === 'added' ? '+' : '-';
  return [
    `${sign} ${path}=${c.type}`,
    ...Object.entries(c.values ?? {}).map(([o, v]) => `${sign} ${path}.${o}=${quote(v)}`),
  ];
}

/** Why there is no Undo, or null. `when` gives the time of another entry when it is on screen. */
export function whyNot(e: HistoryEntry, when: (id: number) => string | null): string | null {
  const { possible, reason, by } = e.undo;
  if (possible || !reason || reason === 'outside') return null;
  const at = by === undefined ? null : when(by);
  if (reason === 'undone') return at ? t('history.no.undone', { when: at }) : t('history.undone.badge');
  if (reason === 'changed')
    return at ? t('history.no.changed', { when: at }) : t('history.no.changedOutside');
  return t(`history.no.${reason}`);
}
