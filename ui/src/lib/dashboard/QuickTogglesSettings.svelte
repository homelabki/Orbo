<!--
  @component
  Choose the dashboard's quick toggles (#36): up to four, shown in the order they were picked. Saved on the
  router (`orbo.main.quick`, #204) as soon as one is ticked. The Settings screen (#64) embeds it; the
  dashboard opens it from "Customize".
-->
<script lang="ts">
  import { backend } from '$api';
  import { t } from '$i18n';
  import { readOnly } from '$lib/access.svelte'; // accounts (#257)
  import Button from '$lib/components/Button.svelte';
  import { describeError } from '$lib/states/describe';
  import { toast } from '$lib/toast.svelte';
  import { MAX_QUICK, quick, type QuickId } from './quick.svelte';

  void quick.load();

  let groups = $state<{ id: string; name: string }[]>([]);
  $effect(() => {
    void backend.parental.status().then((r) => {
      if (r.ok) groups = r.data.groups.map((g) => ({ id: g.id, name: g.name }));
    });
  });

  const firstGroup = $derived(groups[0]?.id);
  /** `pause:*` (the default) means the first group. */
  const norm = (id: QuickId): QuickId => (id === 'pause:*' && firstGroup ? `pause:${firstGroup}` : id);
  const chosen = $derived(quick.ids.map(norm));
  const options = $derived<{ id: QuickId; label: string }[]>([
    { id: 'guest-wifi', label: t('dashboard.quick.guest') },
    ...groups.map((g) => ({
      id: `pause:${g.id}` as QuickId,
      label: t('dashboard.quick.pause', { name: g.name }),
    })),
    { id: 'adblock', label: t('dashboard.quick.adblock') },
    { id: 'vpn-server', label: t('dashboard.quick.vpn') },
  ]);

  let busy = $state(false);
  async function save(run: () => ReturnType<typeof quick.set>) {
    busy = true;
    const r = await run();
    busy = false;
    if (r.ok) return;
    const d = describeError(r.error);
    toast({ tone: 'danger', title: t('dashboard.quick.saveFailed'), body: `${d.reason} ${d.fix}` });
  }
  const toggle = (id: QuickId, on: boolean) =>
    save(() => quick.set(on ? [...chosen, id] : chosen.filter((x) => x !== id)));
</script>

<fieldset class="quick-settings">
  <legend>{t('dashboard.quick.settings', { n: MAX_QUICK })}</legend>
  {#each options as o (o.id)}
    {@const on = chosen.includes(o.id)}
    <label class="opt">
      <input
        type="checkbox"
        checked={on}
        disabled={!quick.loaded || busy || readOnly() || (!on && chosen.length >= MAX_QUICK)}
        onchange={(e) => toggle(o.id, e.currentTarget.checked)}
      />
      <span>{o.label}</span>
      {#if on}<span class="pos" aria-hidden="true">{chosen.indexOf(o.id) + 1}</span>{/if}
    </label>
  {/each}
  <div>
    <Button
      size="sm"
      variant="ghost"
      disabled={!quick.loaded || busy || readOnly()}
      onclick={() => save(() => quick.reset())}
    >
      {t('dashboard.quick.reset')}
    </Button>
  </div>
</fieldset>

<style>
  fieldset {
    border: 0;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  legend {
    padding: 0;
    margin-bottom: 8px;
    font-size: 13px;
    color: var(--ink-muted);
  }
  .opt {
    display: flex;
    align-items: center;
    gap: 10px;
    min-height: var(--touch-target);
    cursor: pointer;
  }
  .pos {
    margin-left: auto;
    min-width: 22px;
    height: 22px;
    border-radius: var(--radius-pill);
    background: var(--accent-tint);
    color: var(--accent-ink);
    font-size: 12px;
    font-weight: 700;
    display: inline-flex;
    align-items: center;
    justify-content: center;
  }
</style>
