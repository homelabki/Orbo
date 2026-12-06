<!--
  @component
  Add a DNS-over-HTTPS provider: one of the known ones, or a custom `https://` resolver URL with the plain
  DNS server used once to find it. The new provider becomes the secondary; staged through `setUpstream`.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import type { DnsUpstreamSet, DohProvider } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Segmented from '$lib/components/Segmented.svelte';
  import { dohArg, fieldError, PROVIDER_IDS, PROVIDERS, splitList } from './model';
  import type { Failure } from './stage';

  interface Props {
    used: DohProvider[];
    onclose: () => void;
    onsave: (u: DnsUpstreamSet) => Promise<Failure | null>;
  }
  let { used, onclose, onsave }: Props = $props();

  type Pick = (typeof PROVIDER_IDS)[number] | 'custom';
  const free = untrack(() => PROVIDER_IDS.filter((id) => !used.some((u) => u.id === id)));
  let pick = $state<Pick>(free[0] ?? 'custom');
  let url = $state('');
  let bootstrap = $state('');
  let busy = $state(false);
  let failure = $state<Failure | null>(null);

  const options = [
    ...free.map((id) => ({ value: id as Pick, label: PROVIDERS[id].name })),
    { value: 'custom' as Pick, label: t('dns.up.custom') },
  ];
  const i = untrack(() => used.length);
  const err = (k: string) => {
    const f = failure?.fields ?? {};
    const hit = Object.keys(f).find((x) => x === k || x.startsWith(`${k}.`));
    return hit ? fieldError(f[hit]) : undefined;
  };

  async function save(e: SubmitEvent) {
    e.preventDefault();
    busy = true;
    const next =
      pick === 'custom'
        ? { id: 'custom' as const, url: url.trim(), bootstrap: splitList(bootstrap) }
        : { id: pick };
    failure = await onsave({ mode: 'encrypted', doh: [...(dohArg(used) ?? []), next] });
    busy = false;
    if (!failure) onclose();
  }
</script>

<Modal
  open
  title={t('dns.up.addTitle')}
  description={t('dns.up.addText')}
  onClose={onclose}
  {busy}
  width={520}
>
  <form id="dns-provider" class="fields" onsubmit={save}>
    <Segmented plain label={t('dns.up.provider')} {options} bind:value={pick} />
    {#if pick === 'custom'}
      <TextField
        label={t('dns.up.url')}
        placeholder="https://dns.example.net/dns-query"
        mono
        required
        error={err(`doh.${i}.url`)}
        bind:value={url}
      />
      <TextField
        label={t('dns.up.bootstrap')}
        hint={err(`doh.${i}.bootstrap`) ? undefined : t('dns.up.bootstrapHint')}
        placeholder="9.9.9.9"
        mono
        required
        error={err(`doh.${i}.bootstrap`)}
        bind:value={bootstrap}
      />
    {:else}
      <p class="muted">
        <span class="mono">{PROVIDERS[pick].url}</span>
      </p>
    {/if}
  </form>
  {#if failure && !err(`doh.${i}`)}
    <Banner tone="danger" flat>{failure.message}</Banner>
  {/if}
  {#snippet footer()}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button type="submit" form="dns-provider" variant="primary" disabled={busy}>{t('dns.up.addSave')}</Button>
  {/snippet}
</Modal>

<style>
  .fields {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .muted {
    margin: 0;
    color: var(--ink-muted);
    font-size: 13px;
  }
  .mono {
    font-family: var(--font-mono);
    overflow-wrap: anywhere;
  }
</style>
