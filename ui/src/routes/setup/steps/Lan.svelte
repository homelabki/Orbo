<!--
  Step 5, LAN (#31, board W5): the router address and network size, the DHCP range and lease time, the
  local domain and the DNS servers (Orbo's encrypted DNS, the provider's, or two custom ones), plus the
  subnets of Guests and Smart home when a port or a Wi-Fi network uses them. Checked as you type (range
  against the subnet, overlaps with the other networks and the uplinks, with a fix-it button for the range)
  and by the router (`wizard.validate`) on Next. A new router address warns that a reconnect is needed.
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte';
  import { backend, type WizardDns, type WizardLan, type WizardPlan, type WizardSubnet } from '$api';
  import { t } from '$i18n';
  import { features } from '$lib/states/features.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import type { IconName } from '$lib/icons';
  import Select from '$lib/components/Select.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { wizard } from '../draft.svelte';
  import type { StepProps } from '../steps';
  import { issueMessage, lanErrors, lanIssues, poolSize, type LanErrors, type WanSubnet } from '../lan/check';
  import { blockSize, ipToInt, isIpv4, moveRange, netOf, netmask } from '../lan/ip';

  let { draft, onChange, onValid, registerNext }: StepProps<WizardLan> = $props();

  const SIZES = [24, 23, 22];
  const SIDE_IDS = ['guest', 'iot'] as const;
  // router packages (#403): https-dns-proxy is installed after the setup.
  $effect(() => void features.ensure());
  const dohMissing = $derived(features.get('doh')?.installed === false);
  const DNS_MODES = ['encrypted', 'provider', 'custom'] as const;
  const DNS_ICON: Record<WizardDns['mode'], IconName> = {
    encrypted: 'dns',
    provider: 'internet',
    custom: 'settings',
  };
  const SIDE = { guest: { address: '192.168.40.1', mask: 24 }, iot: { address: '192.168.30.1', mask: 24 } };
  const uid = $props.id();

  // The draft only seeds the fields; from then on the fields are the truth and every edit is saved.
  // svelte-ignore state_referenced_locally
  let value: WizardLan | undefined = $state(draft ? structuredClone($state.snapshot(draft)) : undefined);
  let base: WizardPlan | null = null;
  /** The router's address today: a different one needs a reconnect. */
  let current: WizardSubnet | undefined = $state();
  let wans: WanSubnet[] = $state([]);
  let uplinkName = $state('');
  let server: LanErrors = $state({});
  let reconnectUrl: string | undefined = $state();
  let showErrors = $state(false);
  let lease = $state('');
  let dns1 = $state('');
  let dns2 = $state('');

  const errors = $derived(value ? lanErrors(value, wans) : {});
  const valid = $derived(!!value && Object.keys(errors).length === 0);
  const pool = $derived(value ? poolSize(value) : 0);
  const moved = $derived(!!value && !!current && isIpv4(value.address) && value.address !== current.address);
  const url = $derived(value ? (reconnectUrl ?? uiUrl(value.address)) : '');
  const used = $derived.by(() => {
    const roles = Object.values(
      (wizard.sections.ports as WizardPlan['ports'])?.roles ?? base?.ports?.roles ?? {},
    );
    const nets = ((wizard.sections.wifi as WizardPlan['wifi'])?.networks ?? []).map((n) => n.network);
    return {
      guest: !!value?.guest || roles.includes('guest') || nets.includes('guest'),
      iot: !!value?.iot || roles.includes('iot') || nets.includes('iot'),
    };
  });
  /** A range that fits the subnet, offered when the current one does not. */
  const fix = $derived.by(() => {
    if (!value || !['lan.dhcp.start', 'lan.dhcp.end'].some((f) => errors[f])) return undefined;
    if (errors['lan.address'] || errors['lan.mask']) return undefined;
    const from = isIpv4(value.dhcp.start) ? { address: value.dhcp.start, mask: value.mask } : value;
    const range = moveRange(value.dhcp, from, value);
    const after = lanErrors({ ...value, dhcp: { ...value.dhcp, ...range } }, wans);
    return after['lan.dhcp.start'] || after['lan.dhcp.end'] ? undefined : range;
  });
  const sizeOptions = $derived(
    [...new Set([...SIZES, value?.mask ?? 24])]
      .filter((m) => m >= 16 && m <= 30)
      .sort((a, b) => b - a)
      .map((m) => ({ value: String(m), label: sizeLabel(m) })),
  );

  function sizeLabel(m: number): string {
    return t('setup.lan.size.option', {
      mask: m,
      count: (blockSize(m) - 2).toLocaleString('en-US'),
    });
  }

  function uiUrl(address: string): string {
    const https = typeof location !== 'undefined' && location.port === '8889';
    return `${https ? 'https' : 'http'}://${address}:${https ? 8889 : 8888}`;
  }

  const fallback = (): WizardLan => ({
    address: '192.168.1.1',
    mask: 24,
    dhcp: { start: '192.168.1.100', end: '192.168.1.250', leasetime: 12 },
    domain: 'lan',
    dns: { mode: 'encrypted' },
  });

  function seed(v: WizardLan) {
    lease = Number.isInteger(v.dhcp.leasetime) && v.dhcp.leasetime > 0 ? String(v.dhcp.leasetime) : '';
    if (v.dns.mode === 'custom') [dns1 = '', dns2 = ''] = v.dns.servers;
  }

  onMount(() => {
    if (value) seed(value);
    const internet = wizard.sections.internet as WizardPlan['internet'];
    void Promise.all([backend.wizard.defaults(), backend.wan.status()]).then(([dr, wr]) => {
      if (dr.ok) {
        base = dr.data;
        if (dr.data.lan) current = { address: dr.data.lan.address, mask: dr.data.lan.mask };
      }
      const uplinks = internet?.uplinks ?? base?.internet?.uplinks ?? [];
      uplinkName = uplinks[0]?.name ?? '';
      const found: WanSubnet[] = [];
      if (wr.ok)
        for (const u of wr.data.uplinks)
          if (u.ipv4 && isIpv4(u.ipv4.address)) found.push({ name: u.name ?? u.interface, subnet: u.ipv4 });
      for (const u of internet?.uplinks ?? [])
        if (u.static && isIpv4(u.static.address))
          found.push({
            name: u.name ?? u.interface,
            subnet: { address: u.static.address, mask: u.static.mask },
          });
      wans = found;
      if (!value) {
        const start = dr.ok && dr.data.lan ? structuredClone(dr.data.lan) : fallback();
        seed(start);
        value = start;
      }
      // A network some port or Wi-Fi uses gets a subnet to edit (the router would pick the same default).
      for (const id of ['guest', 'iot'] as const) if (used[id] && !value[id]) value[id] = { ...SIDE[id] };
    });
    registerNext(next);
    return () => registerNext(null);
  });

  // untrack: saving the draft reads all of it (JSON), which must not make these effects depend on it.
  $effect(() => {
    const v = value && $state.snapshot(value);
    if (v) untrack(() => onChange(v));
  });
  $effect(() => {
    const ok = valid;
    untrack(() => onValid(ok));
  });

  function edited(...fields: string[]) {
    const next = { ...server };
    for (const f of fields) delete next[f];
    if (fields.includes('lan.address')) reconnectUrl = undefined;
    server = next;
  }

  function setDns(mode: WizardDns['mode']) {
    if (!value) return;
    value.dns = mode === 'custom' ? { mode, servers: servers() } : { mode };
    edited('lan.dns.mode', 'lan.dns.servers', 'lan.dns.servers.0', 'lan.dns.servers.1');
  }
  function servers(): string[] {
    return dns2 ? [dns1, dns2] : dns1 ? [dns1] : [];
  }
  function setServer(i: 0 | 1, v: string) {
    if (i === 0) dns1 = v;
    else dns2 = v;
    if (value?.dns.mode === 'custom') value.dns = { mode: 'custom', servers: servers() };
    edited('lan.dns.servers', `lan.dns.servers.${i}`);
  }

  function onDnsKey(e: KeyboardEvent) {
    if (!value) return;
    const by = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[e.key];
    if (!by) return;
    e.preventDefault();
    const i = DNS_MODES.indexOf(value.dns.mode);
    const n = DNS_MODES[(i + by + DNS_MODES.length) % DNS_MODES.length]!;
    setDns(n);
    void tick().then(() => document.getElementById(`${uid}-dns-${n}`)?.focus());
  }

  const fieldId = (field: string) => `${uid}-${field.replaceAll('.', '-')}`;
  /** The message to show under a field: the router's first, then ours once the user has edited something. */
  function err(...fields: string[]): string | undefined {
    for (const f of fields) if (server[f]) return issueMessage(f, server[f]);
    if (!showErrors) return undefined;
    for (const f of fields) if (errors[f]) return issueMessage(f, errors[f]);
    return undefined;
  }

  async function next(): Promise<boolean> {
    if (!value) return false;
    showErrors = true;
    if (!valid) return focusFirst(Object.keys(errors));
    const r = await lanIssues(base, $state.snapshot(value) as WizardLan);
    if (!r) return true;
    reconnectUrl = r.warnings.find((w) => w.field === 'lan.address' && w.code === 'reconnect')?.params
      ?.url as string | undefined;
    if (!r.errors.length) return true;
    const found: LanErrors = {};
    for (const i of r.errors) found[i.field] ??= { code: i.code, ...(i.params ? { params: i.params } : {}) };
    server = found;
    return focusFirst(Object.keys(found));
  }

  async function focusFirst(fields: string[]): Promise<false> {
    await tick();
    for (const f of fields) {
      const el =
        document.getElementById(fieldId(f)) ??
        document.getElementById(fieldId(f.replace(/\.\d+$/, '.0'))) ??
        (f.startsWith('lan.dns') ? document.getElementById(`${uid}-dns-${value!.dns.mode}`) : null);
      if (el) {
        el.focus();
        break;
      }
    }
    return false;
  }

  const ipaddrLines = $derived.by(() => {
    if (!value) return '';
    const same = current && value.address === current.address && value.mask === current.mask;
    return same
      ? `network.lan.proto='static'\nnetwork.lan.ipaddr='${value.address}'\nnetwork.lan.netmask='${netmask(value.mask)}'`
      : `network.lan.proto='static'\nnetwork.lan.ipaddr='${value.address}/${value.mask}'`;
  });
  const dhcpLines = $derived.by(() => {
    if (!value) return '';
    const offset =
      isIpv4(value.dhcp.start) && isIpv4(value.address)
        ? ipToInt(value.dhcp.start) - netOf(value.address, value.mask)
        : 0;
    const lines = [
      `dhcp.lan.start='${offset}'`,
      `dhcp.lan.limit='${pool}'`,
      `dhcp.lan.leasetime='${value.dhcp.leasetime}h'`,
      `dhcp.@dnsmasq[0].domain='${value.domain}'`,
    ];
    if (value.dns.mode === 'provider') lines.push(`dhcp.@dnsmasq[0].noresolv='0'`);
    else {
      const list = value.dns.mode === 'encrypted' ? ['127.0.0.1#5053', '127.0.0.1#5054'] : value.dns.servers;
      lines.push(`dhcp.@dnsmasq[0].noresolv='1'`, `dhcp.@dnsmasq[0].server='${list.join(' ')}'`);
    }
    return lines.join('\n');
  });
</script>

{#if !value}
  <Skeleton lines={6} announce />
{:else}
  <div class="lan" onfocusout={() => (showErrors = true)}>
    {#if moved}
      <Banner tone="warning" title={t('setup.lan.reconnect.title')}>
        {t('setup.lan.reconnect.text', { url })}
      </Banner>
    {:else if current}
      <Banner tone="info" title={t('setup.lan.same.title')}>
        {t('setup.lan.same.text', { address: current.address })}
      </Banner>
    {/if}

    <div class="grid">
      <div class="col">
        <Card title={t('setup.lan.addresses.title')} meta={t('setup.lan.addresses.meta')}>
          <div class="fields">
            <TextField
              id={fieldId('lan.address')}
              label={t('setup.lan.address.label')}
              mono
              inputmode="decimal"
              autocomplete="off"
              spellcheck="false"
              value={value.address}
              oninput={(e) => {
                value!.address = e.currentTarget.value.trim();
                edited('lan.address', 'lan.dhcp.start', 'lan.dhcp.end');
              }}
              hint={t('setup.lan.address.hint')}
              error={err('lan.address')}
            />
            <Select
              id={fieldId('lan.mask')}
              label={t('setup.lan.size.label')}
              options={sizeOptions}
              value={String(value.mask)}
              onchange={(e) => {
                value!.mask = +e.currentTarget.value;
                edited('lan.mask', 'lan.dhcp.start', 'lan.dhcp.end');
              }}
              error={err('lan.mask')}
            />
            <TextField
              id={fieldId('lan.dhcp.start')}
              label={t('setup.lan.start.label')}
              mono
              inputmode="decimal"
              autocomplete="off"
              spellcheck="false"
              value={value.dhcp.start}
              oninput={(e) => {
                value!.dhcp.start = e.currentTarget.value.trim();
                edited('lan.dhcp.start', 'lan.dhcp.end');
              }}
              error={err('lan.dhcp.start')}
            />
            <TextField
              id={fieldId('lan.dhcp.end')}
              label={t('setup.lan.end.label')}
              mono
              inputmode="decimal"
              autocomplete="off"
              spellcheck="false"
              value={value.dhcp.end}
              oninput={(e) => {
                value!.dhcp.end = e.currentTarget.value.trim();
                edited('lan.dhcp.start', 'lan.dhcp.end');
              }}
              error={err('lan.dhcp.end')}
            />
            {#if fix || (pool > 0 && !errors['lan.dhcp.start'] && !errors['lan.dhcp.end'])}
              <div class="pool span">
                {#if fix}
                  <span class="warn"><Icon name="alert" size={16} /></span>
                  <span>{t('setup.lan.fix.text')}</span>
                  <Button
                    size="sm"
                    onclick={() => {
                      const { start, end } = fix!;
                      value!.dhcp.start = start;
                      value!.dhcp.end = end;
                      edited('lan.dhcp.start', 'lan.dhcp.end');
                    }}
                  >
                    {t('setup.lan.fix.action', fix)}
                  </Button>
                {:else}
                  <span class="ok"><Icon name="check" size={16} /></span>
                  <span>
                    <strong class="num">
                      {t('setup.lan.pool.count', { count: pool.toLocaleString('en-US') })}
                    </strong>
                    {t('setup.lan.pool.text')}
                  </span>
                {/if}
              </div>
            {/if}
            <TextField
              id={fieldId('lan.dhcp.leasetime')}
              label={t('setup.lan.lease.label')}
              inputmode="numeric"
              autocomplete="off"
              suffix={t('setup.lan.lease.suffix')}
              value={lease}
              oninput={(e) => {
                lease = e.currentTarget.value.trim();
                value!.dhcp.leasetime = /^\d{1,4}$/.test(lease) ? +lease : 0;
                edited('lan.dhcp.leasetime');
              }}
              hint={t('setup.lan.lease.hint')}
              error={err('lan.dhcp.leasetime')}
            />
            <TextField
              id={fieldId('lan.domain')}
              label={t('setup.lan.domain.label')}
              mono
              autocomplete="off"
              autocapitalize="off"
              spellcheck="false"
              maxlength={253}
              value={value.domain}
              oninput={(e) => {
                value!.domain = e.currentTarget.value.trim().toLowerCase();
                edited('lan.domain');
              }}
              hint={t('setup.lan.domain.hint', { domain: value.domain || 'home.lan' })}
              error={err('lan.domain')}
            />
          </div>
        </Card>

        {#if value.guest || value.iot}
          <Card title={t('setup.lan.side.title')} meta={t('setup.lan.side.meta')}>
            <div class="fields">
              {#each SIDE_IDS as id (id)}
                {#if value[id]}
                  <TextField
                    id={fieldId(`lan.${id}.address`)}
                    label={t(`setup.lan.side.${id}`)}
                    mono
                    inputmode="decimal"
                    autocomplete="off"
                    spellcheck="false"
                    value={value[id].address}
                    oninput={(e) => {
                      value![id]!.address = e.currentTarget.value.trim();
                      edited(`lan.${id}.address`);
                    }}
                    error={err(`lan.${id}.address`)}
                  />
                  <Select
                    id={fieldId(`lan.${id}.mask`)}
                    label={t(`setup.lan.side.${id}.size`)}
                    options={SIZES.map((m) => ({ value: String(m), label: sizeLabel(m) }))}
                    value={String(value[id].mask)}
                    onchange={(e) => {
                      value![id]!.mask = +e.currentTarget.value;
                      edited(`lan.${id}.mask`, `lan.${id}.address`);
                    }}
                    error={err(`lan.${id}.mask`)}
                  />
                {/if}
              {/each}
            </div>
          </Card>
        {/if}
      </div>

      <Card title={t('setup.lan.dns.title')} meta={t('setup.lan.dns.meta')}>
        <div
          role="radiogroup"
          aria-label={t('setup.lan.dns.title')}
          class="choices"
          tabindex="-1"
          onkeydown={onDnsKey}
        >
          {#each DNS_MODES as mode (mode)}
            {const on = $derived(value.dns.mode === mode)}
            <div class={['choice-wrap', mode === 'custom' && 'boxed']}>
              <button
                type="button"
                role="radio"
                id="{uid}-dns-{mode}"
                class="choice"
                aria-checked={on}
                tabindex={on ? 0 : -1}
                onclick={() => setDns(mode)}
              >
                <span class="ico"><Icon name={DNS_ICON[mode]} size={22} /></span>
                <span class="choice-text">
                  <span class="choice-title">
                    <strong>{t(`setup.lan.dns.${mode}`)}</strong>
                    {#if mode === 'encrypted'}<Badge tone="info">{t('setup.lan.dns.recommended')}</Badge>{/if}
                  </span>
                  <span class="muted small">
                    {mode === 'provider' && uplinkName
                      ? t('setup.lan.dns.provider.named', { name: uplinkName })
                      : t(`setup.lan.dns.${mode}.text`)}
                    {#if mode === 'encrypted' && dohMissing}{t('setup.lan.dns.encrypted.later')}{/if}
                  </span>
                </span>
                <span class="radio" aria-hidden="true"></span>
              </button>
              {#if mode === 'custom'}
                <div class={['servers', !on && 'off']}>
                  <TextField
                    id={fieldId('lan.dns.servers.0')}
                    label={t('setup.lan.dns.first')}
                    placeholder="9.9.9.9"
                    mono
                    inputmode="decimal"
                    autocomplete="off"
                    disabled={!on}
                    value={dns1}
                    oninput={(e) => setServer(0, e.currentTarget.value.trim())}
                    error={on ? err('lan.dns.servers.0', 'lan.dns.servers') : undefined}
                  />
                  <TextField
                    id={fieldId('lan.dns.servers.1')}
                    label={t('setup.lan.dns.second')}
                    placeholder="1.1.1.1"
                    mono
                    inputmode="decimal"
                    autocomplete="off"
                    disabled={!on}
                    value={dns2}
                    oninput={(e) => setServer(1, e.currentTarget.value.trim())}
                    error={on ? err('lan.dns.servers.1') : undefined}
                  />
                </div>
              {/if}
            </div>
          {/each}
        </div>
        {#if server['lan.dns.mode']}
          <p class="dns-error" role="alert">{issueMessage('lan.dns.mode', server['lan.dns.mode'])}</p>
        {/if}
      </Card>
    </div>

    <details class="adv">
      <summary>
        <Icon name="chevron-right" size={16} />{t('setup.lan.advanced')}
        <span class="muted mono files">
          /etc/config/network · /etc/config/dhcp{value.dns.mode === 'encrypted'
            ? ' · /etc/config/https-dns-proxy'
            : ''}
        </span>
      </summary>
      <div class="pres">
        <pre class="mono">{ipaddrLines}</pre>
        <pre class="mono">{dhcpLines}</pre>
      </div>
    </details>
  </div>
{/if}

<style>
  .lan {
    container-type: inline-size;
    display: flex;
    flex-direction: column;
    gap: 24px;
  }
  .grid {
    display: grid;
    grid-template-columns: minmax(0, 7fr) minmax(0, 5fr);
    gap: 16px;
    align-items: start;
  }
  .col {
    display: flex;
    flex-direction: column;
    gap: 16px;
    min-width: 0;
  }
  .fields {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 16px;
    padding-top: 4px;
  }
  .span {
    grid-column: 1 / -1;
  }
  @container (max-width: 760px) {
    .grid {
      grid-template-columns: minmax(0, 1fr);
    }
  }
  @container (max-width: 460px) {
    .fields,
    .servers {
      grid-template-columns: minmax(0, 1fr);
    }
    .servers {
      padding-left: 16px;
    }
    .pres {
      grid-template-columns: minmax(0, 1fr);
    }
  }
  .pool {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px;
    margin-top: -6px;
    font-size: 13px;
    line-height: 18px;
  }
  .ok {
    display: inline-flex;
    color: var(--success);
  }
  .warn {
    display: inline-flex;
    color: var(--warning);
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  .mono {
    font-family: var(--font-mono);
  }
  .choices {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .choice-wrap.boxed {
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    background: var(--surface);
  }
  .choice {
    display: flex;
    align-items: center;
    gap: 14px;
    width: 100%;
    min-height: 44px;
    text-align: left;
    font: inherit;
    color: var(--ink);
    cursor: pointer;
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    background: var(--surface);
    padding: 16px;
  }
  .boxed .choice {
    border-color: transparent;
  }
  .choice:hover {
    background: var(--surface-sunken);
  }
  .choice:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  .choice[aria-checked='true'] {
    border: 2px solid var(--accent);
    background: var(--accent-tint);
    padding: 15px;
  }
  .ico {
    width: 44px;
    height: 44px;
    border-radius: 12px;
    background: var(--surface-sunken);
    color: var(--ink);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .choice[aria-checked='true'] .ico {
    background: var(--surface);
    color: var(--accent);
  }
  .choice-text {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 3px;
  }
  .choice-title {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px;
  }
  .radio {
    width: 20px;
    height: 20px;
    border-radius: 99px;
    border: 2px solid var(--border-strong);
    flex-shrink: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    box-sizing: border-box;
  }
  .choice[aria-checked='true'] .radio {
    border-color: var(--accent);
  }
  .choice[aria-checked='true'] .radio::after {
    content: '';
    width: 10px;
    height: 10px;
    border-radius: 99px;
    background: var(--accent);
  }
  .servers {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 12px;
    padding: 12px 16px 16px 74px;
  }
  .servers.off {
    opacity: 0.5;
  }
  .dns-error {
    margin: 12px 0 0;
    font-size: 13px;
    line-height: 18px;
    font-weight: 500;
    color: var(--danger);
  }
  .adv {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
  }
  .adv summary {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 10px;
    min-height: 44px;
    box-sizing: border-box;
    padding: 12px 16px;
    cursor: pointer;
    font-size: 13px;
    font-weight: 600;
    list-style: none;
  }
  .adv summary::-webkit-details-marker {
    display: none;
  }
  .adv[open] summary > :global(:first-child) {
    transform: rotate(90deg);
  }
  .adv summary:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
    border-radius: var(--radius-lg);
  }
  .files {
    font-weight: 400;
    overflow-wrap: anywhere;
  }
  .pres {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 16px;
    padding: 0 16px 16px;
  }
  pre {
    margin: 0;
    padding: 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-size: 12px;
    line-height: 18px;
    color: var(--ink);
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }
</style>
