<!--
  @component
  Local names and safety: DNS rebind protection (`orbo.dns setFiltering`) and the local domain devices are
  reachable under (`dhcp.<dnsmasq>.domain` + `local`, plain UCI ops). Both are staged into safe apply.
-->
<script lang="ts">
  import { backend } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { isLocalDomain, localDomain, localDomainOps, type Configs } from './model';
  import { stageDns, stageOps, type Failure } from './stage';

  interface Props {
    rebind: boolean;
    cfg: Configs;
  }

  let { rebind, cfg }: Props = $props();

  const saved = $derived(localDomain(cfg));
  let on = $state(false);
  let domain = $state('');
  let seenRebind: boolean | null = null;
  let seenDomain: string | null = null;
  $effect(() => {
    if (rebind !== seenRebind) on = seenRebind = rebind;
  });
  $effect(() => {
    if (saved !== seenDomain) domain = seenDomain = saved;
  });

  let busy = $state(false);
  let failure = $state<Failure | null>(null);
  let error = $state<string | undefined>();

  async function toggle(next: boolean) {
    busy = true;
    failure = await stageDns(() => backend.dns.setFiltering({ rebind_protection: next }));
    busy = false;
    if (failure) on = rebind;
  }

  const value = $derived(domain.trim().toLowerCase().replace(/\.$/, ''));
  const dirty = $derived(value !== saved);

  async function save(e: SubmitEvent) {
    e.preventDefault();
    error = undefined;
    if (!isLocalDomain(value)) return (error = t('dns.error.localDomain'));
    busy = true;
    failure = await stageOps(localDomainOps(cfg, value), t('dns.label.localDomain'));
    busy = false;
  }

  const example = $derived(`nas.${(isLocalDomain(value) ? value : saved) || 'lan'}`);
</script>

<Card title={t('dns.safety.title')}>
  <Toggle
    label={t('dns.safety.rebind')}
    description={t('dns.safety.rebindText')}
    bind:checked={on}
    disabled={busy}
    onchange={(e) => toggle(e.currentTarget.checked)}
  />
  <div class="sep"></div>
  <form class="local" onsubmit={save}>
    <span class="local-text">
      <span aria-hidden="true">{t('dns.safety.domain')}</span>
      <span class="desc">
        {t('dns.safety.domainText')} <span class="mono">{example}</span>
      </span>
    </span>
    <span class="local-field">
      <TextField
        id="dns-local-domain"
        label={t('dns.safety.domain')}
        class="field"
        mono
        {error}
        bind:value={domain}
      />
      {#if dirty}
        <Button type="submit" variant="primary" disabled={busy}>{t('dns.save')}</Button>
      {/if}
    </span>
  </form>
  {#if failure}
    <Banner tone="danger" flat>{failure.message}</Banner>
  {/if}
</Card>

<style>
  .sep {
    height: 1px;
    background: var(--border);
  }
  .local {
    display: flex;
    gap: 16px;
    align-items: flex-start;
    flex-wrap: wrap;
  }
  .local-text {
    display: flex;
    flex-direction: column;
    gap: 2px;
    flex: 1 1 220px;
    min-width: 0;
  }
  .desc {
    color: var(--ink-muted);
    font-size: 13px;
  }
  .mono {
    font-family: var(--font-mono);
  }
  .local-field {
    display: flex;
    gap: 8px;
    align-items: flex-start;
    flex: 0 1 300px;
    min-width: 0;
  }
  .local-field :global(.field) {
    flex: 1;
    min-width: 0;
  }
  /* The visible label is the one on the left; the field's own label stays for screen readers only. */
  .local-field :global(.field label) {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip: rect(0 0 0 0);
    white-space: nowrap;
  }
</style>
