// Plain-language text for the apply flow: change groups, values, check names, outcome lines. Pure, no runes.
import type { ApplyStatus, HealthCheck, HealthCheckId, PendingChange, UciValue } from '$api';
import { t } from '$i18n';

export interface ChangeGroup {
  /** The label given when the changes were staged, or null for unlabelled ones. */
  label: string | null;
  changes: PendingChange[];
}

/** Changes grouped by label, in staging order; unlabelled changes come last. */
export function groupChanges(changes: PendingChange[]): ChangeGroup[] {
  const groups: ChangeGroup[] = [];
  const byLabel = new Map<string, ChangeGroup>();
  const other: ChangeGroup = { label: null, changes: [] };
  for (const c of changes) {
    if (!c.label) {
      other.changes.push(c);
      continue;
    }
    let g = byLabel.get(c.label);
    if (!g) {
      g = { label: c.label, changes: [] };
      byLabel.set(c.label, g);
      groups.push(g);
    }
    g.changes.push(c);
  }
  if (other.changes.length) groups.push(other);
  return groups;
}

/** "5 GHz channel, Guest network and 2 more" for the pending banner. */
export function summarize(changes: PendingChange[], max = 2): string {
  const names = groupChanges(changes).map((g) => g.label ?? t('apply.review.other'));
  if (names.length <= max + 1) return names.join(', ');
  return t('apply.pending.more', { list: names.slice(0, max).join(', '), n: names.length - max });
}

const show = (v: UciValue | undefined) => (Array.isArray(v) ? v.join(', ') : (v ?? ''));

/** What the change does, for the "New value" column. */
export function describeValue(c: PendingChange): string {
  switch (c.op) {
    case 'set':
      return show(c.value);
    case 'add':
      return t('apply.op.add', { type: show(c.value) });
    case 'remove':
      return t('apply.op.remove');
    case 'list-add':
      return t('apply.op.listAdd', { value: show(c.value) });
    case 'list-del':
      return t('apply.op.listDel', { value: show(c.value) });
    case 'rename':
      return t('apply.op.rename', { value: show(c.value) });
    case 'order':
      return t('apply.op.order');
    default:
      return show(c.value);
  }
}

/** Where the change lands: "radio1 · channel". */
export function describeTarget(c: PendingChange): string {
  return c.option ? `${c.section} · ${c.option}` : c.section;
}

const quote = (v: UciValue | undefined) =>
  Array.isArray(v) ? v.map((x) => `'${x}'`).join(' ') : v === undefined ? '' : `'${v}'`;

/** One `uci changes`-style line for "Advanced details". */
export function rawLine(c: PendingChange): string {
  const path = [c.config, c.section, c.option].filter(Boolean).join('.');
  switch (c.op) {
    case 'remove':
      return `-${path}`;
    case 'add':
      return `${path}=${show(c.value)}`;
    case 'list-add':
      return `${path}+=${quote(c.value)}`;
    case 'list-del':
      return `${path}-=${quote(c.value)}`;
    case 'rename':
      return `@${path}=${show(c.value)}`;
    case 'order':
      return `${path}=^${show(c.value)}`;
    default:
      return `${path}=${quote(c.value)}`;
  }
}

/** What restarts, for the review dialog's description. */
export function impact(changes: PendingChange[]): string {
  const configs = new Set(changes.map((c) => c.config));
  if (configs.has('network') || configs.has('firewall')) return t('apply.review.network');
  if (configs.has('wireless')) return t('apply.review.wifi');
  if (configs.has('poe') && configs.size === 1) return t('apply.review.poe'); // PoE (#402)
  return t('apply.review.generic');
}

export const checkName = (id: HealthCheckId): string => t(`apply.check.${id}`);

/** Tooltip and screen-reader text for one check. */
export function checkText(c: HealthCheck): string {
  if (c.status === 'skipped') {
    const why = c.detail === 'not-configured' ? 'not-configured' : 'down-before';
    return t(`apply.checkSkipped.${why}`, { check: checkName(c.id) });
  }
  return `${checkName(c.id)}: ${t(`apply.checkStatus.${c.status}`)}`;
}

/** Router Unix time as "14:07" (h23: never "24:07"). Shared by every screen's clock (#307, UI budget). */
export function clockTime(at: number): string {
  return new Date(at * 1000).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
}

/** The outcome banner's tone, title and body. */
export function outcomeText(
  last: NonNullable<ApplyStatus['last']>,
  timeout: number,
): { tone: 'warning' | 'danger'; title: string; body: string } {
  const time = clockTime(last.at);
  const reason = last.reason ?? '';
  if (reason.startsWith('check:')) {
    const id = reason.slice(6) as HealthCheckId;
    return {
      tone: 'danger',
      title: t('apply.outcome.check'),
      body: t('apply.outcome.checkBody', { check: checkName(id), time }),
    };
  }
  if (last.outcome === 'reverted')
    return {
      tone: 'warning',
      title: t('apply.outcome.reverted'),
      body: t('apply.outcome.revertedBody', { time }),
    };
  if (reason === 'timeout')
    return {
      tone: 'warning',
      title: t('apply.outcome.reverted'),
      body: t('apply.outcome.timeoutBody', { time, n: timeout }),
    };
  return { tone: 'warning', title: t('apply.outcome.reverted'), body: t('apply.outcome.lostBody') };
}
