// Cable health (#393): what `orbo.ports health` found, as sentences for the LAN screen.
import type { CableHealth, PortInfo } from '$api';
import { t } from '$i18n';
import { linkSpeed } from '$lib/units';

export interface CableIssue {
  id: string;
  tone: 'info' | 'warning' | 'danger';
  title: string;
  text: string;
  /** The button that answers it: `resetHealth(device, what)`. */
  reset?: { device: string; what: 'speed' | 'errors'; label: string };
}

/** The problems, the most urgent first: loop, slow links and errors, ports held back by STP. */
export function issuesOf(h: CableHealth, ports: PortInfo[]): CableIssue[] {
  const label = (d: string) => ports.find((p) => p.device === d)?.label ?? d;
  const out: CableIssue[] = [];
  if (h.loop) {
    const many = h.loop.devices.length > 1;
    out.push({
      id: 'loop',
      tone: 'danger',
      title: t('lan.cables.loop.title'),
      text: t(many ? 'lan.cables.loop.many' : 'lan.cables.loop.one', {
        ports: h.loop.devices.map(label).join(', '),
      }),
    });
  }
  for (const p of h.ports) {
    const params = { label: label(p.device) };
    if (p.slow)
      out.push({
        id: `${p.device}-slow`,
        tone: 'warning',
        title: t('lan.cables.slow.title', {
          ...params,
          speed: linkSpeed(p.slow.speed),
          usual: linkSpeed(p.slow.usual),
        }),
        text: t('lan.cables.slow.text'),
        reset: { device: p.device, what: 'speed', label: t('lan.cables.slow.normal') },
      });
    if (p.errors !== undefined)
      out.push({
        id: `${p.device}-errors`,
        tone: 'warning',
        title: t('lan.cables.errors.title', params),
        text: t('lan.cables.errors.text', { count: p.errors }),
        reset: { device: p.device, what: 'errors', label: t('lan.cables.errors.replaced') },
      });
  }
  for (const p of h.ports)
    if (p.paused)
      out.push({
        id: `${p.device}-paused`,
        tone: 'info',
        title: t('lan.cables.paused.title', { label: label(p.device) }),
        text: t('lan.cables.paused.text'),
      });
  return out;
}
