<!--
  @component
  "Add an uplink": join a Wi-Fi network (WWAN), a 4G modem (only when one is detected), or a PPPoE line.
-->
<script lang="ts">
  import type { WanOverview } from '$api';
  import { t } from '$i18n';
  import type { IconName } from '$lib/icons';
  import Badge from '$lib/components/Badge.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';

  interface Props {
    overview: WanOverview;
    /** A Wi-Fi uplink is already configured. */
    hasWwan: boolean;
    /** At least one wired uplink is configured (PPPoE needs a WAN port). */
    hasWired: boolean;
    onpick: (kind: 'wwan' | 'modem' | 'pppoe') => void;
  }

  let { overview, hasWwan, hasWired, onpick }: Props = $props();

  const uid = $props.id();
  const choices = $derived<
    { kind: 'wwan' | 'modem' | 'pppoe'; icon: IconName; disabled: boolean; badge?: string }[]
  >([
    {
      kind: 'wwan',
      icon: 'wifi',
      disabled: hasWwan,
      badge: hasWwan ? t('internet.add.wwanDone') : undefined,
    },
    {
      kind: 'modem',
      icon: 'backup',
      disabled: !overview.modems.length,
      badge: overview.modems.length ? undefined : t('internet.add.noModem'),
    },
    {
      kind: 'pppoe',
      icon: 'internet',
      disabled: !hasWired,
      badge: hasWired ? undefined : t('internet.add.noPort'),
    },
  ]);
</script>

<Card title={t('internet.add.title')} class="add">
  <p class="lead">{t('internet.add.lead')}</p>
  <div class="choices" id="add-uplink">
    {#each choices as c (c.kind)}
      <button
        type="button"
        class="choice"
        aria-disabled={c.disabled || undefined}
        aria-describedby={c.badge ? `${uid}-${c.kind} ${uid}-${c.kind}-b` : `${uid}-${c.kind}`}
        onclick={() => c.disabled || onpick(c.kind)}
      >
        <span class={['ico', c.disabled && 'muted-ico']}><Icon name={c.icon} size={20} /></span>
        <span class="text">
          <strong>{t(`internet.add.${c.kind}`)}</strong>
          <span id="{uid}-{c.kind}" class="hint">{t(`internet.add.${c.kind}Hint`)}</span>
        </span>
        {#if c.badge}
          <span id="{uid}-{c.kind}-b"><Badge tone="neutral">{c.badge}</Badge></span>
        {:else}
          <Icon name="chevron-right" size={18} />
        {/if}
      </button>
    {/each}
  </div>
</Card>

<style>
  .lead {
    margin: 0;
    font-size: 13px;
    color: var(--ink-muted);
  }
  .choices {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .choice {
    display: flex;
    align-items: center;
    gap: 12px;
    width: 100%;
    min-height: 44px;
    padding: 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    background: var(--surface);
    font: inherit;
    color: var(--ink);
    text-align: left;
    cursor: pointer;
  }
  .choice:hover:not([aria-disabled]) {
    background: var(--surface-sunken);
  }
  .choice[aria-disabled] {
    cursor: default;
  }
  .choice[aria-disabled] strong {
    color: var(--ink-muted);
  }
  .ico {
    width: 40px;
    height: 40px;
    border-radius: 12px;
    display: flex;
    align-items: center;
    justify-content: center;
    background: var(--accent-tint);
    color: var(--accent-ink);
    flex-shrink: 0;
  }
  .ico.muted-ico {
    background: var(--surface-sunken);
    color: var(--ink-muted);
  }
  .text {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
  }
  .hint {
    font-size: 13px;
    color: var(--ink-muted);
  }
</style>
