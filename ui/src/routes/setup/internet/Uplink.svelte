<!--
  One wired (or 4G) uplink of the Internet step (W4): its role tag, name and port, the connection type
  (DHCP, PPPoE with an optional VLAN ID, static IP, or 4G when a modem is detected) and what answered when
  the router probed the port (`wan.detect`).
-->
<script lang="ts">
  import { tick } from 'svelte';
  import type { ModemInfo, PortInfo, WizardUplink } from '$api';
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { linkSpeed } from '$lib/units';
  import DhcpFields from '$lib/uplink/DhcpFields.svelte';
  import { isProvider, kindOf, type UplinkKind } from '$lib/uplink/uplink';
  import { PROTOS, withProto, type Probe } from './plan';

  interface Props {
    uplink: WizardUplink;
    index: number;
    port?: PortInfo;
    modems: ModemInfo[];
    probe?: Probe;
    /** Message for a field path (`internet.uplinks.<i>.…`), when it has a problem to show. */
    err: (field: string) => string | undefined;
    fieldId: (field: string) => string;
    onChange: (u: WizardUplink) => void;
    onProbe: () => void;
    /** The Orange login whose password the router already has (#425). */
    saved?: string;
  }

  let { uplink, index, port, modems, probe, err, fieldId, onChange, onProbe, saved }: Props = $props();

  const uid = $props.id();
  const f = $derived(`internet.uplinks.${index}`);
  const where = $derived(
    port
      ? [
          t('ports.port', { label: port.label }),
          port.name,
          port.carrier ? linkSpeed(port.speed) : t('ports.noLink'),
        ]
          .filter(Boolean)
          .join(' · ')
      : t('setup.internet.noPort'),
  );
  const what = $derived(port?.name ?? (port ? t('ports.port', { label: port.label }) : ''));
  const kind = $derived(kindOf(uplink)); // a provider is DHCP with its profile (#425)
  const enabled = (p: UplinkKind) => p !== 'modem' || modems.length > 0;

  function setProto(p: UplinkKind) {
    if (!enabled(p) || kind === p) return;
    onChange(withProto(uplink, p, modems[0]?.device));
  }

  function onSegKey(e: KeyboardEvent) {
    const by = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[e.key];
    if (!by) return;
    e.preventDefault();
    const list = PROTOS.filter(enabled);
    const n = list[(list.indexOf(kind) + by + list.length) % list.length]!;
    setProto(n);
    void tick().then(() => document.getElementById(`${uid}-proto-${n}`)?.focus());
  }

  const pppoe = $derived(uplink.pppoe ?? { username: '', password: '' });
  const st = $derived(uplink.static ?? { address: '', mask: 24, gateway: '', dns: [] });
  const modem = $derived(uplink.modem ?? { device: modems[0]?.device ?? '', apn: '' });
  const pinNeeded = $derived(modems.find((m) => m.device === modem.device)?.pin_required);
  let showPass = $state(false);

  function num(v: string): number | undefined {
    const s = v.trim();
    return s === '' ? undefined : /^\d+$/.test(s) ? Number(s) : NaN;
  }
  function setDns(j: 0 | 1, v: string) {
    const dns = [st.dns[0] ?? '', st.dns[1] ?? ''];
    dns[j] = v.trim();
    onChange({ ...uplink, static: { ...st, dns: dns[1] ? dns : dns[0] ? [dns[0]] : [] } });
  }
</script>

{#snippet dhcp()}
  <DhcpFields
    value={uplink}
    onChange={(v) => onChange({ ...uplink, ...v })}
    err={(k) => err(`${f}.${k}`)}
    fieldId={(k) => fieldId(`${f}.${k}`)}
    {saved}
  />
{/snippet}

<div class="uplink">
  <div class="who">
    <div class="row">
      <RoleTag role={uplink.interface}>{t(`setup.internet.tag.${uplink.interface}`)}</RoleTag>
      <strong class="name">{uplink.name ?? t(`setup.internet.defaultName.${uplink.interface}`)}</strong>
    </div>
    <span class="muted">{where}</span>
  </div>

  <div class="how">
    <div class="type">
      <span class="text-label" id="{uid}-type">{t('setup.internet.type')}</span>
      <div
        class="seg"
        role="radiogroup"
        aria-labelledby="{uid}-type"
        id={fieldId(`${f}.proto`)}
        tabindex="-1"
      >
        {#each PROTOS as p (p)}
          <button
            type="button"
            role="radio"
            id="{uid}-proto-{p}"
            aria-checked={kind === p}
            tabindex={kind === p ? 0 : -1}
            disabled={!enabled(p)}
            aria-describedby={!enabled(p) ? `${uid}-nomodem` : undefined}
            onclick={() => setProto(p)}
            onkeydown={onSegKey}
          >
            {t(`setup.internet.proto.${p}`)}
          </button>
        {/each}
      </div>
      {#if !modems.length}
        <span id="{uid}-nomodem" class="muted small">{t('setup.internet.noModem')}</span>
      {/if}
    </div>
    {#if err(`${f}.proto`)}<span class="error">{err(`${f}.proto`)}</span>{/if}

    <!-- The check cannot see a line that only answers on its VLAN or to the provider's box (#425). -->
    {#if uplink.proto !== 'modem' && !isProvider(kind)}
      <div
        class={[
          'found',
          probe?.state === 'done' && (probe.result.dhcp || probe.result.pppoe) ? 'ok' : 'none',
        ]}
      >
        {#if !port}
          <Icon name="info" size={18} />
          <span>{t('setup.internet.noPort')}</span>
        {:else if !probe || probe.state === 'checking'}
          <span class="spin" aria-hidden="true"></span>
          <span role="status">{t('setup.internet.detect.checking', { port: port.label })}</span>
        {:else if probe.state === 'failed'}
          <Icon name="alert" size={18} />
          <span>{t('setup.internet.detect.failed')}</span>
          <Button variant="ghost" size="sm" icon="refresh" onclick={onProbe}>
            {t('setup.internet.detect.again')}
          </Button>
        {:else if probe.result.dhcp}
          {const d = $derived(probe.result.dhcp)}
          <span class="ok-ico"><Icon name="check" size={18} /></span>
          <span>
            <strong>{t('setup.internet.detect.dhcp', { what })}</strong>
            <span class="num">{d.address}</span>
          </span>
          <span class="muted num extra">
            {[
              d.gateway ? t('setup.internet.detect.gateway', { ip: d.gateway }) : '',
              d.ipv6_prefix ? t('setup.internet.detect.ipv6', { mask: d.ipv6_prefix.mask }) : '',
            ]
              .filter(Boolean)
              .join(' · ')}
          </span>
        {:else if probe.result.pppoe}
          <span class="ok-ico"><Icon name="check" size={18} /></span>
          <strong>{t('setup.internet.detect.pppoe', { what })}</strong>
          {#if uplink.proto !== 'pppoe'}
            <Button variant="ghost" size="sm" onclick={() => setProto('pppoe')}>
              {t('setup.internet.detect.usePppoe')}
            </Button>
          {/if}
        {:else}
          <Icon name="info" size={18} />
          <span>
            {probe.result.carrier
              ? t('setup.internet.detect.nothing', { port: port.label })
              : t('setup.internet.detect.noCable', { port: port.label })}
          </span>
          <Button variant="ghost" size="sm" icon="refresh" onclick={onProbe}>
            {t('setup.internet.detect.again')}
          </Button>
        {/if}
      </div>
    {/if}

    {#if uplink.proto === 'pppoe'}
      <div class="grid">
        <TextField
          label={t('setup.internet.pppoe.username')}
          id={fieldId(`${f}.pppoe.username`)}
          value={pppoe.username}
          autocomplete="off"
          error={err(`${f}.pppoe.username`)}
          oninput={(e) => onChange({ ...uplink, pppoe: { ...pppoe, username: e.currentTarget.value } })}
        />
        <TextField
          label={t('setup.internet.pppoe.password')}
          id={fieldId(`${f}.pppoe.password`)}
          type={showPass ? 'text' : 'password'}
          value={pppoe.password}
          autocomplete="off"
          error={err(`${f}.pppoe.password`)}
          oninput={(e) => onChange({ ...uplink, pppoe: { ...pppoe, password: e.currentTarget.value } })}
        >
          {#snippet end()}
            <button
              type="button"
              class="eye"
              aria-pressed={showPass}
              aria-label={t('setup.internet.showPassword')}
              onclick={() => (showPass = !showPass)}
            >
              <Icon name={showPass ? 'eye-off' : 'eye'} size={18} />
            </button>
          {/snippet}
        </TextField>
        <TextField
          label={t('setup.internet.pppoe.vlan')}
          id={fieldId(`${f}.pppoe.vlan`)}
          inputmode="numeric"
          value={pppoe.vlan === undefined ? '' : String(pppoe.vlan)}
          hint={t('setup.internet.pppoe.vlanHint')}
          error={err(`${f}.pppoe.vlan`)}
          oninput={(e) => {
            const vlan = num(e.currentTarget.value);
            const { vlan: _old, ...rest } = pppoe;
            void _old;
            onChange({ ...uplink, pppoe: vlan === undefined ? rest : { ...rest, vlan } });
          }}
        />
      </div>
    {:else if uplink.proto === 'static'}
      <div class="grid">
        <TextField
          label={t('setup.internet.static.address')}
          id={fieldId(`${f}.static.address`)}
          inputmode="decimal"
          mono
          value={st.address}
          error={err(`${f}.static.address`)}
          oninput={(e) => onChange({ ...uplink, static: { ...st, address: e.currentTarget.value.trim() } })}
        />
        <TextField
          label={t('setup.internet.static.mask')}
          id={fieldId(`${f}.static.mask`)}
          inputmode="numeric"
          mono
          value={String(st.mask)}
          hint={t('setup.internet.static.maskHint')}
          error={err(`${f}.static.mask`)}
          oninput={(e) => onChange({ ...uplink, static: { ...st, mask: num(e.currentTarget.value) ?? NaN } })}
        />
        <TextField
          label={t('setup.internet.static.gateway')}
          id={fieldId(`${f}.static.gateway`)}
          inputmode="decimal"
          mono
          value={st.gateway}
          error={err(`${f}.static.gateway`)}
          oninput={(e) => onChange({ ...uplink, static: { ...st, gateway: e.currentTarget.value.trim() } })}
        />
        <TextField
          label={t('setup.internet.static.dns1')}
          id={fieldId(`${f}.static.dns.0`)}
          inputmode="decimal"
          mono
          value={st.dns[0] ?? ''}
          error={err(`${f}.static.dns.0`)}
          oninput={(e) => setDns(0, e.currentTarget.value)}
        />
        <TextField
          label={t('setup.internet.static.dns2')}
          id={fieldId(`${f}.static.dns.1`)}
          inputmode="decimal"
          mono
          value={st.dns[1] ?? ''}
          error={err(`${f}.static.dns.1`)}
          oninput={(e) => setDns(1, e.currentTarget.value)}
        />
      </div>
    {:else if isProvider(kind)}
      <div class="stack">{@render dhcp()}</div>
    {:else if kind === 'dhcp'}
      <details open={uplink.vlan !== undefined || !!uplink.macaddr}>
        <summary>{t('uplink.more')}</summary>
        <div class="grid">{@render dhcp()}</div>
      </details>
    {:else if uplink.proto === 'modem'}
      <p class="muted small">
        {t('setup.internet.modem.found', {
          model: modems.find((m) => m.device === modem.device)?.model ?? t('setup.internet.modem.unknown'),
        })}
      </p>
      <div class="grid">
        <TextField
          label={t('setup.internet.modem.apn')}
          id={fieldId(`${f}.modem.apn`)}
          value={modem.apn}
          hint={t('setup.internet.modem.apnHint')}
          error={err(`${f}.modem.apn`)}
          oninput={(e) => onChange({ ...uplink, modem: { ...modem, apn: e.currentTarget.value.trim() } })}
        />
        {#if pinNeeded}
          <TextField
            label={t('setup.internet.modem.pin')}
            id={fieldId(`${f}.modem.pin`)}
            inputmode="numeric"
            type="password"
            value={modem.pin ?? ''}
            error={err(`${f}.modem.pin`)}
            oninput={(e) => onChange({ ...uplink, modem: { ...modem, pin: e.currentTarget.value.trim() } })}
          />
        {/if}
      </div>
    {/if}
  </div>
</div>

<style>
  .uplink {
    display: grid;
    grid-template-columns: 220px minmax(0, 1fr);
    gap: 20px;
    align-items: start;
    padding: 16px 0;
  }
  .who,
  .how {
    display: flex;
    flex-direction: column;
    gap: 10px;
    min-width: 0;
  }
  .who {
    gap: 6px;
  }
  .row {
    display: flex;
    align-items: center;
    gap: 8px;
    min-width: 0;
  }
  .name {
    font-size: 15px;
    line-height: 20px;
    overflow-wrap: anywhere;
  }
  .muted {
    color: var(--ink-muted);
    font-size: 13px;
    line-height: 18px;
  }
  .small {
    font-size: 12px;
    line-height: 16px;
    margin: 0;
  }
  .error {
    color: var(--danger);
    font-size: 12px;
    font-weight: 500;
  }
  .type {
    display: flex;
    align-items: center;
    gap: 8px 12px;
    flex-wrap: wrap;
  }
  .seg {
    display: inline-flex;
    flex-wrap: wrap;
    border: 1px solid var(--border-strong);
    border-radius: var(--radius-md);
    overflow: hidden;
    background: var(--surface);
    outline: none;
  }
  .seg button {
    font: inherit;
    font-size: 13px;
    font-weight: 600;
    color: var(--ink);
    background: transparent;
    border: 0;
    border-right: 1px solid var(--border);
    padding: 0 14px;
    min-height: 36px;
    cursor: pointer;
  }
  .seg button:last-child {
    border-right: 0;
  }
  .seg button[aria-checked='true'] {
    background: var(--accent);
    color: var(--on-accent);
  }
  .seg button:disabled {
    color: var(--ink-muted);
    cursor: not-allowed;
  }
  .seg button:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: -2px;
  }
  .found {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 6px 10px;
    padding: 10px 12px;
    border-radius: var(--radius-md);
    font-size: 13px;
    line-height: 18px;
    background: var(--surface-sunken);
  }
  .found.ok {
    background: var(--success-tint);
  }
  .ok-ico {
    display: inline-flex;
    color: var(--success);
  }
  .extra {
    margin-left: auto;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .spin {
    width: 14px;
    height: 14px;
    border-radius: 99px;
    border: 2px solid var(--border-strong);
    border-top-color: var(--accent);
    animation: spin 0.9s linear infinite;
  }
  @keyframes spin {
    to {
      transform: rotate(360deg);
    }
  }
  @media (prefers-reduced-motion: reduce) {
    .spin {
      animation: none;
    }
  }
  .stack {
    display: grid;
    gap: 12px;
    max-width: 520px;
  }
  summary {
    cursor: pointer;
    font-size: 13px;
    min-height: 24px;
  }
  details .grid {
    margin-top: 10px;
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 12px;
  }
  .eye {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    width: 36px;
    height: 36px;
    margin-right: -8px;
    border: 0;
    border-radius: var(--radius-sm);
    background: transparent;
    color: var(--ink-muted);
    cursor: pointer;
  }
  .eye:focus-visible {
    outline: 2px solid var(--focus-ring);
  }
  @media (max-width: 899.98px) {
    .uplink {
      grid-template-columns: minmax(0, 1fr);
      gap: 12px;
    }
  }
  @media (max-width: 639.98px) {
    .grid {
      grid-template-columns: minmax(0, 1fr);
    }
    .seg {
      display: grid;
      grid-template-columns: repeat(2, minmax(0, 1fr));
      width: 100%;
    }
    .seg button {
      min-height: 44px;
      border-bottom: 1px solid var(--border);
    }
    .seg button:nth-child(2n) {
      border-right: 0;
    }
    .seg button:last-child {
      grid-column: 1 / -1; /* seven types: the last one has a row of its own */
      border-bottom: 0;
    }
    summary {
      min-height: 44px;
      align-content: center;
    }
    .eye {
      width: 44px;
      height: 44px;
    }
    .extra {
      margin-left: 0;
      flex-basis: 100%;
    }
  }
</style>
