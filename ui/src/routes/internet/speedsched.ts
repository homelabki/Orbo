// Scheduled speed tests (#397): the form of the dialog and the sentences of the card. Pure.
import type { SpeedSchedule, SpeedScheduleInput, SpeedScheduleLine } from '$api';
import { t } from '$i18n';
import { dataAmount } from './allowance';

export interface LineForm {
  iface: string;
  enabled: boolean;
  /** Mbps as typed; empty = not given. */
  down: string;
  up: string;
  allow_metered: boolean;
}

export interface ScheduleForm extends Omit<SpeedScheduleInput, 'lines' | 'frequency' | 'day'> {
  frequency: string;
  day: string;
  lines: LineForm[];
}

const mbpsText = (kbit: number) => (kbit ? String(kbit / 1000) : '');

/** Lines never set up start ticked when a test costs nothing: testable and without a data allowance. */
export function formOf(s: SpeedSchedule): ScheduleForm {
  const fresh = !s.enabled && !s.lines.some((l) => l.enabled);
  return {
    enabled: s.enabled || fresh,
    frequency: s.frequency,
    day: s.day,
    time: s.time,
    lines: s.lines.map((l) => ({
      iface: l.iface,
      enabled: l.enabled || (fresh && l.up && l.testable && !l.metered),
      down: mbpsText(l.down_kbit),
      up: mbpsText(l.up_kbit),
      allow_metered: l.allow_metered,
    })),
  };
}

/** "500" or "0,8" Mbps → kbit/s, empty → 0, null when it is not a speed the router takes. */
export function parseMbps(text: string): number | null {
  const s = text.trim().replace(',', '.');
  if (!s) return 0;
  if (!/^\d{1,6}(\.\d+)?$/.test(s)) return null;
  const k = Math.round(Number(s) * 1000);
  return k >= 100 && k <= 1e8 ? k : null;
}

export type FormErrors = Record<string, true>;

/** The `setSchedule` arguments, or the fields that are wrong (`time`, `lines`, `<iface>.down`, `<iface>.up`). */
export function inputOf(f: ScheduleForm): { input: SpeedScheduleInput } | { errors: FormErrors } {
  const errors: FormErrors = {};
  const lines = f.lines.map((l) => {
    const down = parseMbps(l.down);
    const up = parseMbps(l.up);
    if (down === null) errors[`${l.iface}.down`] = true;
    if (up === null) errors[`${l.iface}.up`] = true;
    return {
      iface: l.iface,
      enabled: l.enabled,
      down_kbit: down ?? 0,
      up_kbit: up ?? 0,
      allow_metered: l.allow_metered,
    };
  });
  if (!/^\d\d:\d\d$/.test(f.time)) errors.time = true;
  if (f.enabled && !lines.some((l) => l.enabled)) errors.lines = true;
  if (Object.keys(errors).length) return { errors };
  return {
    input: {
      enabled: f.enabled,
      frequency: f.frequency as SpeedScheduleInput['frequency'],
      day: f.day as SpeedScheduleInput['day'],
      time: f.time,
      lines,
    },
  };
}

/** Data a month of tests takes on a line. */
export const monthly = (l: SpeedScheduleLine, frequency: string) =>
  dataAmount(l.estimate * (frequency === 'weekly' ? 4.35 : 30.4));

/** "Every day at 04:00", "Every week, Sunday at 04:00" or "Off". */
export function whenText(s: SpeedSchedule): string {
  if (!s.enabled) return t('internet.speedsched.off');
  return s.frequency === 'weekly'
    ? t('internet.speedsched.weekly', { day: t(`maint.day.${s.day}`), time: s.time })
    : t('internet.speedsched.daily', { time: s.time });
}

/** What the last scheduled test of a line says, with its tone. */
export function lastText(
  s: SpeedSchedule,
  l: SpeedScheduleLine,
): { text: string; tone: 'success' | 'warning' | 'neutral' } | null {
  const last = l.last;
  if (!s.enabled || !l.enabled || !last) return null;
  if (l.alerted) return { text: t('internet.speedsched.alerted', { n: s.alert_after }), tone: 'warning' };
  switch (last.verdict) {
    case 'ok':
      return { text: t('internet.speedsched.ok'), tone: 'success' };
    case 'low':
      return {
        text: t('internet.speedsched.low', { pct: s.low_pct, n: l.low, max: s.alert_after }),
        tone: 'warning',
      };
    case 'unrated':
      return { text: t('internet.speedsched.unrated'), tone: 'neutral' };
    case 'failed':
      return { text: t('internet.speedsched.failed'), tone: 'neutral' };
    default:
      return { text: t(`internet.speedsched.${last.verdict}.${last.reason}`), tone: 'neutral' };
  }
}
