<!--
  @component
  The bridge VLANs: id, network, the ports that carry it untagged (from the port roles) and tagged (for
  VLAN-aware switches). Edit opens the tagged ports (and removal of a VLAN added here).
-->
<script lang="ts">
  import type { PortInfo } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { netTitle } from './format';
  import type { Vlan } from './model';

  interface Props {
    vlans: Vlan[];
    ports: PortInfo[];
    onadd: () => void;
    onedit: (v: Vlan) => void;
    /** Guest and Smart home carried to access points (#353); absent without such a network. */
    shared?: boolean;
    /** Stages the change; resolves to what went wrong, or null. */
    onshare: (on: boolean) => Promise<string | null>;
  }

  let { vlans, ports, onadd, onedit, shared, onshare }: Props = $props();

  let busy = $state(false);
  let failure = $state<string | null>(null);
  async function share(on: boolean) {
    busy = true;
    failure = await onshare(on);
    busy = false;
  }

  const labels = (devs: string[]) =>
    devs.length
      ? devs.map((d) => t('ports.port', { label: ports.find((p) => p.device === d)?.label ?? d })).join(', ')
      : t('lan.vlans.none');
</script>

<Card title={t('lan.vlans.title')} meta={t('lan.vlans.meta')}>
  {#snippet action()}
    <Button variant="ghost" size="sm" icon="plus" onclick={onadd}>{t('lan.vlans.add')}</Button>
  {/snippet}
  {#if vlans.length}
    <div class="wrap">
      <table>
        <caption class="sr-only">{t('lan.vlans.title')}</caption>
        <thead>
          <tr>
            <th scope="col">{t('lan.vlans.vlan')}</th>
            <th scope="col">{t('lan.vlans.network')}</th>
            <th scope="col">{t('lan.vlans.untagged')}</th>
            <th scope="col">{t('lan.vlans.tagged')}</th>
            <th scope="col"><span class="sr-only">{t('lan.actions')}</span></th>
          </tr>
        </thead>
        <tbody>
          {#each vlans as v (v.section)}
            <tr id="vlan-{v.vid}" tabindex="-1">
              <td class="num"><strong>{v.vid}</strong></td>
              <td>
                {#if v.network}
                  <RoleTag role={v.network.role}>{netTitle(v.network)}</RoleTag>
                {:else}
                  <span class="muted">{t('lan.vlans.noNetwork')}</span>
                {/if}
              </td>
              <td class="num">{labels(v.untagged)}</td>
              <td class="num muted">{labels(v.tagged)}</td>
              <td class="end">
                <Button
                  size="sm"
                  variant="ghost"
                  aria-label={t('lan.vlans.edit', { vlan: v.vid })}
                  onclick={() => onedit(v)}
                >
                  {t('lan.edit')}
                </Button>
              </td>
            </tr>
          {/each}
        </tbody>
      </table>
    </div>
  {:else}
    <p class="muted">{t('lan.vlans.empty')}</p>
  {/if}
  {#if shared !== undefined}
    <div class="share">
      <Toggle
        label={t('lan.share.label')}
        description={t('lan.share.text')}
        checked={shared}
        disabled={busy}
        onchange={(e) => share(e.currentTarget.checked)}
      />
      {#if failure}<Banner tone="danger">{failure}</Banner>{/if}
    </div>
  {/if}
</Card>

<style>
  .share {
    border-top: 1px solid var(--border);
    margin-top: 12px;
    padding-top: 12px;
  }
  .wrap {
    overflow-x: auto;
  }
  table {
    width: 100%;
    border-collapse: collapse;
    font-size: 13px;
  }
  th {
    text-align: left;
    font-size: 12px;
    font-weight: 600;
    color: var(--ink-muted);
    padding: 0 8px 8px 0;
    border-bottom: 1px solid var(--border);
    white-space: nowrap;
  }
  td {
    padding: 8px 8px 8px 0;
    border-bottom: 1px solid var(--border);
    vertical-align: middle;
  }
  tr:last-child td {
    border-bottom: 0;
  }
  tr:focus-visible {
    outline: 2px solid var(--focus-ring);
  }
  .end {
    text-align: right;
    padding-right: 0;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
</style>
