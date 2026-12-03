<!--
  @component
  Traffic rules (`config rule`), read-only: LuCI edits them, Orbo keeps them as they are. Each row has the
  id `rule-<section>` that the search palette jumps to.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import { loadLuci, luci } from '$lib/luci-status.svelte';
  import type { RuleRow } from './model';

  let { rules, extra }: { rules: RuleRow[]; extra: number } = $props();

  const custom = $derived(rules.filter((r) => r.origin === 'custom').length);
  // luci links (#222): "Edit in LuCI" only when LuCI is installed, on its ports.
  loadLuci();
  const link = $derived(
    luci.page(
      'admin/network/firewall/rules',
      'https://openwrt.org/docs/guide-user/firewall/firewall_configuration',
    ),
  );
  const TONE = { allow: 'success', block: 'danger', other: 'neutral' } as const;
</script>

<Card title={t('firewall.rules.title')} meta={t('firewall.rules.meta', { count: custom })}>
  {#snippet action()}
    {#if luci.installed}
      <Button size="sm" iconEnd="external" href={link} target="_blank">
        {t('firewall.rules.luci')}
      </Button>
    {/if}
  {/snippet}
  <p class="muted small">{t('firewall.rules.text')}</p>
  {#if rules.length}
    <ul class="rules" aria-label={t('firewall.rules.list')}>
      {#each rules as r (r.section)}
        <li id="rule-{r.section}" class={{ off: !r.enabled }} tabindex="-1">
          <div class="line">
            <strong class="name">{r.name}</strong>
            {#if r.origin !== 'custom'}
              <span class="origin">{t(`firewall.rule.${r.origin}`)}</span>
            {/if}
            <span class="badge">
              {#if r.enabled}
                <Badge tone={TONE[r.action]}>{t(`firewall.rule.${r.action}`)}</Badge>
              {:else}
                <Badge tone="neutral" dot={false}>{t('firewall.rule.off')}</Badge>
              {/if}
            </span>
          </div>
          <span class="muted small summary">{r.summary}</span>
        </li>
      {/each}
    </ul>
  {:else}
    <p class="muted small">{t('firewall.rules.none')}</p>
  {/if}
  {#if extra}
    <p class="muted small">{t('firewall.rules.extra', { count: extra })}</p>
  {/if}
</Card>

<style>
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
    line-height: 19px;
  }
  .rules {
    list-style: none;
    margin: 0;
    padding: 0;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  li {
    display: flex;
    flex-direction: column;
    gap: 2px;
    padding: 9px 12px;
    border-bottom: 1px solid var(--border);
    scroll-margin: 80px;
  }
  li:last-child {
    border-bottom: 0;
  }
  li.off .name {
    color: var(--ink-muted);
  }
  .line {
    display: flex;
    align-items: center;
    gap: 8px;
    min-width: 0;
  }
  .name {
    font-size: 14px;
    min-width: 0;
    overflow-wrap: anywhere;
  }
  .origin {
    font-size: 12px;
    color: var(--ink-muted);
    border: 1px solid var(--border);
    border-radius: 999px;
    padding: 0 8px;
    white-space: nowrap;
  }
  .badge {
    margin-left: auto;
    flex-shrink: 0;
  }
  .summary {
    overflow-wrap: anywhere;
  }
</style>
