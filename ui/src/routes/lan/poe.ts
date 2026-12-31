// PoE (#402): how a port's power reads. Pure.
import type { PoePort } from '$api';
import { lang, t } from '$i18n';

/** "9.4", "370" in the language of the UI. */
export const watts = (w: number): string => w.toLocaleString(lang(), { maximumFractionDigits: 1 });

/** "On · 9.4 W". `enabled` counts what is staged, `state` is what the port does now. */
export function poeText(p: PoePort): string {
  if (p.restarting) return t('lan.poe.state.restarting');
  if (!p.enabled) return t(`lan.poe.state.${p.state === 'off' ? 'disabled' : 'pendingOff'}`);
  return t(`lan.poe.state.${p.state}`, { w: watts(p.watts ?? 0) });
}
