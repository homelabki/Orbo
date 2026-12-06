// Units shared by several screens (the `unit.*` strings). Not loaded by the app shell.
import { t } from '$i18n';

/** A port's or a device's link speed: "2.5 Gbps", "100 Mbps"; '' when unknown. */
export function linkSpeed(mbit: number | undefined): string {
  if (!mbit) return '';
  return mbit >= 1000 ? t('unit.gbps', { n: +(mbit / 1000).toFixed(1) }) : t('unit.mbps', { n: mbit });
}
