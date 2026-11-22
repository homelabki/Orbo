// Demo build only: "Try safe apply" in the demo strip stages a harmless, labelled Wi-Fi change (5 GHz channel
// 44 ↔ 36 and width 80 ↔ 160 MHz) so the whole flow can be seen before any settings screen exists.
import { backend as defaultBackend, type Backend } from '$api';
import { t } from '$i18n';
import { describeError } from '$lib/states/describe';
import { toast } from '$lib/toast.svelte';
import { apply as globalStore, type ApplyStore } from './apply.svelte';

export async function tryDemoApply(
  store: ApplyStore = globalStore,
  api: Backend = defaultBackend,
): Promise<void> {
  if (store.pending > 0 && !store.active) return store.openReview();
  const radio = await api.uci.section('wireless', 'radio1');
  const channel = radio.ok && radio.data.channel === '36' ? '44' : '36';
  const htmode = radio.ok && radio.data.htmode === 'HE160' ? 'HE80' : 'HE160';
  const steps = [
    [{ op: 'set', config: 'wireless', section: 'radio1', values: { channel } }, t('demo.label.channel')],
    [{ op: 'set', config: 'wireless', section: 'radio1', values: { htmode } }, t('demo.label.width')],
  ] as const;
  for (const [op, label] of steps) {
    const r = await store.stage([op], label);
    if (!r.ok) {
      const text = describeError(r.error);
      toast(
        r.error.kind === 'conflict'
          ? { title: t('apply.conflict.stage'), tone: 'warning' }
          : { title: text.title, body: text.reason, tone: 'danger' },
      );
      return;
    }
  }
}
