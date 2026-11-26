<!--
  @component
  Allowlist: domains (and their subdomains) that are never blocked, as removable chips, plus an add field.
  Staged through `orbo.dns setFiltering({ allow })`.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { domainOf } from './model';
  import type { Failure } from './stage';

  interface Props {
    allow: string[];
    onchange: (allow: string[]) => Promise<Failure | null>;
  }

  let { allow, onchange }: Props = $props();

  let domain = $state('');
  let error = $state<string | undefined>();
  let busy = $state(false);
  let failure = $state<Failure | null>(null);

  async function send(next: string[]) {
    busy = true;
    failure = await onchange(next);
    busy = false;
    return failure;
  }

  async function add(e: SubmitEvent) {
    e.preventDefault();
    error = undefined;
    const d = domainOf(domain);
    if (!d) return (error = t('dns.error.domain'));
    if (allow.includes(d)) return (error = t('dns.allow.already', { domain: d }));
    if (allow.length >= 500) return (error = t('dns.error.too-many'));
    if (!(await send([...allow, d]))) domain = '';
  }
</script>

<Card title={t('dns.allow.title')} meta={t('dns.allow.meta')}>
  {#if allow.length}
    <ul class="chips" aria-label={t('dns.allow.title')}>
      {#each allow as a (a)}
        <li class="chip">
          <span class="mono">{a}</span>
          <button
            type="button"
            class="x"
            disabled={busy}
            aria-label={t('dns.allow.remove', { domain: a })}
            title={t('dns.allow.remove', { domain: a })}
            onclick={() => send(allow.filter((x) => x !== a))}
          >
            <Icon name="close" size={14} />
          </button>
        </li>
      {/each}
    </ul>
  {:else}
    <p class="muted">{t('dns.allow.none')}</p>
  {/if}
  <form class="inline" onsubmit={add}>
    <TextField
      class="grow"
      label={t('dns.allow.addLabel')}
      placeholder="shop.example.com"
      mono
      {error}
      bind:value={domain}
    />
    <Button type="submit" icon="plus" disabled={busy || !domain.trim()}>{t('dns.allow.add')}</Button>
  </form>
  {#if failure}
    <Banner tone="danger" flat>{failure.message}</Banner>
  {/if}
</Card>

<style>
  .chips {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }
  .chip {
    display: inline-flex;
    align-items: center;
    gap: 2px;
    padding: 0 2px 0 10px;
    min-height: 30px;
    max-width: 100%;
    border: 1px solid var(--border);
    border-radius: var(--radius-pill);
    background: var(--surface-sunken);
  }
  .mono {
    font-family: var(--font-mono);
    font-size: 13px;
    color: var(--ink);
    overflow-wrap: anywhere;
  }
  .x {
    width: 26px;
    height: 26px;
    flex: none;
    border: 0;
    border-radius: 99px;
    background: transparent;
    color: var(--ink-muted);
    display: flex;
    align-items: center;
    justify-content: center;
    cursor: pointer;
  }
  .x:hover {
    background: var(--border);
    color: var(--ink);
  }
  .x:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 1px;
  }
  .muted {
    margin: 0;
    color: var(--ink-muted);
    font-size: 13px;
  }
  .inline {
    display: flex;
    gap: 8px;
    align-items: flex-end;
  }
  .inline :global(.grow) {
    flex: 1;
    min-width: 0;
  }
  @media (pointer: coarse) {
    .chip {
      min-height: var(--touch-target);
    }
    .x {
      width: var(--touch-target);
      height: var(--touch-target);
    }
  }
  @media (max-width: 520px) {
    .inline {
      flex-direction: column;
      align-items: stretch;
    }
  }
</style>
