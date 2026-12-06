<!--
  @component
  Settings of the selected network: router address, subnet, DHCP (on, range, lease time) and, for Home, the
  local domain. Save stages them into safe apply. A new Home address warns that this page moves.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { href } from '$lib/router.svelte';
  import { blockSize, intToIp, ipToInt, isIpv4, moveRange } from '../setup/lan/ip';
  import { stage } from '../internet/stage';
  import {
    domainOf,
    LEASES,
    MASKS,
    networkErrors,
    networkOps,
    type Configs,
    type Errors,
    type Network,
  } from './model';
  import { leaseLabel, netTitle } from './format';
  import { tn } from '../wifi/format';

  interface Props {
    network: Network;
    networks: Network[];
    cfg: Configs;
    /** This browser reaches Orbo through this network. */
    browserHere: boolean;
  }

  let { network: n, networks, cfg, browserHere }: Props = $props();

  // svelte-ignore state_referenced_locally
  const home = n.id === 'lan';
  // svelte-ignore state_referenced_locally
  let address = $state(n.address);
  // svelte-ignore state_referenced_locally
  let mask = $state(String(n.mask));
  // svelte-ignore state_referenced_locally
  let dhcp = $state(n.dhcp);
  // svelte-ignore state_referenced_locally
  let start = $state(n.start);
  // svelte-ignore state_referenced_locally
  let end = $state(n.end);
  // svelte-ignore state_referenced_locally
  let leasetime = $state(n.leasetime);
  // svelte-ignore state_referenced_locally
  let domain = $state(home ? domainOf(cfg) : '');
  let errors = $state<Errors>({});
  let failure = $state<string | null>(null);
  let busy = $state(false);

  const masks = $derived(
    [...new Set([...MASKS, n.mask])].map((m) => ({
      value: String(m),
      label: `${intToIp(2 ** 32 - blockSize(m))} (/${m})`,
    })),
  );
  const leases = $derived(
    [...new Set([...LEASES, n.leasetime])].map((v) => ({ value: v, label: leaseLabel(v) })),
  );
  const room = $derived(Math.max(0, blockSize(+mask) - 3));
  const poolSize = $derived(
    isIpv4(start) && isIpv4(end) ? Math.max(0, ipToInt(end) - ipToInt(start) + 1) : 0,
  );
  const moved = $derived(home && browserHere && address.trim() !== n.address && isIpv4(address.trim()));
  const settings = () => ({
    address: address.trim(),
    mask: +mask,
    dhcp,
    start: start.trim(),
    end: end.trim(),
    leasetime,
    ...(home ? { domain: domain.trim() } : {}),
  });
  const dirty = $derived(networkOps(cfg, n, settings()).length > 0);
  const err = (f: string) => {
    const e = errors[f];
    return e ? t(`lan.error.${e.code}`, e.params) : undefined;
  };

  /** A new subnet carries the DHCP range along (192.168.1.100–250 → 10.0.0.100–250). */
  function retarget() {
    const a = address.trim();
    if (!isIpv4(a)) return;
    const r = moveRange({ start, end }, { address: n.address, mask: n.mask }, { address: a, mask: +mask });
    start = r.start;
    end = r.end;
  }

  async function save(e: SubmitEvent) {
    e.preventDefault();
    const v = settings();
    errors = networkErrors(n.id, v, networks);
    if (Object.keys(errors).length) return;
    busy = true;
    failure = await stage(networkOps(cfg, n, v), t('lan.label.network', { name: netTitle(n) }));
    busy = false;
  }
</script>

<Card
  title={netTitle(n)}
  meta={n.vlan && n.vlan > 1 ? t('lan.net.metaVlan', { vlan: n.vlan }) : t('lan.net.meta')}
>
  <form class="form" onsubmit={save} novalidate aria-label={t('lan.net.form', { name: netTitle(n) })}>
    <div class="set">
      <div class="text">
        <strong>{t('lan.net.address')}</strong>
        <span class="desc">{t('lan.net.addressText', { name: netTitle(n) })}</span>
      </div>
      <TextField
        class="field"
        label={t('lan.net.address')}
        bind:value={address}
        error={err('address')}
        onchange={retarget}
        inputmode="decimal"
        autocomplete="off"
      />
    </div>
    {#if moved}
      <Banner tone="warning" title={t('lan.net.moved.title')}>
        {t('lan.net.moved.body', { address: address.trim() })}
      </Banner>
    {/if}
    <div class="set">
      <div class="text">
        <strong>{t('lan.net.mask')}</strong>
        <span class="desc">{tn('lan.net.room', room)}</span>
      </div>
      <Select
        class="field"
        label={t('lan.net.mask')}
        options={masks}
        bind:value={mask}
        error={err('mask')}
        onchange={retarget}
      />
    </div>
    <div class="row">
      <Toggle label={t('lan.net.dhcp')} description={t('lan.net.dhcpText')} bind:checked={dhcp} />
    </div>
    {#if dhcp}
      <div class="set">
        <div class="text">
          <strong>{t('lan.net.range')}</strong>
          <span class="desc">{tn('lan.net.rangeText', poolSize)}</span>
        </div>
        <div class="range">
          <TextField
            label={t('lan.net.first')}
            bind:value={start}
            error={err('start')}
            inputmode="decimal"
            autocomplete="off"
          />
          <TextField
            label={t('lan.net.last')}
            bind:value={end}
            error={err('end')}
            inputmode="decimal"
            autocomplete="off"
          />
        </div>
      </div>
      <div class="set">
        <div class="text">
          <strong>{t('lan.net.lease')}</strong>
          <span class="desc">{t('lan.net.leaseText')}</span>
        </div>
        <Select class="field" label={t('lan.net.lease')} options={leases} bind:value={leasetime} />
      </div>
    {/if}
    {#if home}
      <div class="set">
        <div class="text">
          <strong>{t('lan.net.domain')}</strong>
          <span class="desc">{t('lan.net.domainText', { domain: domain.trim() || 'home.lan' })}</span>
        </div>
        <TextField
          class="field"
          label={t('lan.net.domain')}
          bind:value={domain}
          error={err('domain')}
          mono
          autocomplete="off"
          spellcheck="false"
        />
      </div>
      <div class="set">
        <div class="text">
          <strong>{t('lan.net.dns')}</strong>
          <span class="desc">{t('lan.net.dnsText')}</span>
        </div>
        <a class="link" href={href('/dns')}>{t('lan.net.dnsLink')}<Icon name="chevron-right" size={14} /></a>
      </div>
    {/if}
    {#if failure}
      <Banner tone="danger" title={t('lan.net.failed')}>{failure}</Banner>
    {/if}
    <div class="foot">
      <Button type="submit" variant="primary" disabled={busy || !dirty}>{t('lan.net.save')}</Button>
    </div>
  </form>
</Card>

<style>
  .form {
    display: flex;
    flex-direction: column;
  }
  .set {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px 24px;
    padding: 14px 0;
    border-top: 1px solid var(--border);
  }
  .set:first-child {
    border-top: 0;
    padding-top: 0;
  }
  .row {
    border-top: 1px solid var(--border);
    padding: 4px 0;
  }
  .text {
    flex: 1 1 200px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .desc {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
  .set :global(.field) {
    flex: 0 1 220px;
    min-width: 0;
  }
  .set :global(.label),
  .range :global(.label) {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip: rect(0 0 0 0);
    white-space: nowrap;
  }
  .range {
    display: flex;
    gap: 8px;
    flex: 0 1 320px;
    min-width: 0;
  }
  .range > :global(*) {
    flex: 1;
    min-width: 0;
  }
  .link {
    display: inline-flex;
    align-items: center;
    gap: 2px;
    font-size: 13px;
    color: var(--accent-ink);
    min-height: 24px;
  }
  .foot {
    display: flex;
    justify-content: flex-end;
    padding-top: 14px;
    border-top: 1px solid var(--border);
  }
  @media (max-width: 639.98px) {
    .set :global(.field),
    .range {
      flex: 1 1 100%;
    }
    .link {
      min-height: var(--touch-target);
    }
  }
</style>
