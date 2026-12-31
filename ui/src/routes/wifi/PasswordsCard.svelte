<!--
  @component
  Several passwords on one Wi-Fi name (#392): each has a name and leads to Home, Guest or Smart home. What the
  network loses (WPA3, fast roaming) is said before the change; everything is staged into safe apply.
-->
<script lang="ts">
  import {
    backend,
    type ApiError,
    type WifiPassEntry,
    type WifiPassSecret,
    type WifiPassStatus,
    type WifiPassTarget,
  } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { describeError } from '$lib/states/describe';
  import { netName } from './format';
  import type { WifiNet } from './model';
  import Qr from './Qr.svelte';

  let { status: s, nets }: { status: WifiPassStatus; nets: WifiNet[] } = $props();

  const NETS: WifiPassTarget[] = ['lan', 'guest', 'iot'];

  type Dialog =
    | { kind: 'add' }
    | { kind: 'revoke'; pass: WifiPassEntry }
    | { kind: 'show'; pass: WifiPassEntry; secret: WifiPassSecret };
  let dialog = $state<Dialog | null>(null);
  let busy = $state(false);
  let failure = $state<string | null>(null);
  let fields = $state<Record<string, string>>({});
  let section = $state('');
  let name = $state('');
  let to = $state<string>('lan');
  let key = $state('');

  const usable = $derived(s.networks.filter((n) => !n.reason));
  const net = $derived(usable.find((n) => n.section === section));
  const away = $derived(!!net && to !== net.network);
  // The first reason a network of this Wi-Fi is not offered as a target.
  const blocked = $derived(net?.targets && NETS.map((n) => net.targets![n]).find((r) => r !== 'ok'));

  function explain(e: ApiError): string {
    if (e.kind === 'conflict') return t('apply.conflict.stage');
    const f = e.fields ?? {};
    if (f.role) return t('wifi.pw.why.follower');
    if (f.passwords) return t('wifi.pw.err.too-many', { n: s.max });
    if (f.section && f.section !== 'not-found') return t(`wifi.pw.why.${f.section}`);
    const d = describeError(e);
    return `${d.reason} ${d.fix}`;
  }

  function open(d: Dialog) {
    failure = null;
    fields = {};
    dialog = d;
  }

  function openAdd() {
    const first = usable.find((n) => n.network === 'lan') ?? usable[0];
    section = first?.section ?? '';
    to = first?.network ?? 'lan';
    name = key = '';
    open({ kind: 'add' });
  }

  async function add(e: SubmitEvent) {
    e.preventDefault();
    failure = null;
    fields = {};
    busy = true;
    const r = await backend.wifiPass.add({
      section,
      name: name.trim(),
      to: to as WifiPassTarget,
      ...(key ? { key } : {}),
    });
    await apply.refresh();
    busy = false;
    if (r.ok) {
      key = '';
      dialog = null;
      return;
    }
    const f = r.error.fields ?? {};
    if (f.name || f.key || f.to) fields = f;
    else failure = explain(r.error);
  }

  async function revoke(p: WifiPassEntry) {
    busy = true;
    const r = await backend.wifiPass.revoke(p.id);
    await apply.refresh();
    busy = false;
    if (r.ok) dialog = null;
    else failure = explain(r.error);
  }

  async function show(p: WifiPassEntry) {
    failure = null;
    busy = true;
    const r = await backend.wifiPass.show(p.id);
    busy = false;
    if (r.ok) open({ kind: 'show', pass: p, secret: r.data });
    else failure = explain(r.error);
  }

  const err = (f: 'name' | 'key' | 'to') =>
    fields[f] &&
    t(
      f === 'to'
        ? `wifi.pw.to.${fields[f]}`
        : `wifi.pw.err.${f}.${fields[f] === 'exists' ? 'exists' : 'bad'}`,
    );
</script>

<Card title={t('wifi.pw.title')}>
  <div class="body">
    <p class="muted">{t('wifi.pw.lead')}</p>
    <!-- An access point that follows does not know their names. -->
    {#if s.ready && s.passwords.length}
      <ul>
        {#each s.passwords as p (p.id)}
          <li>
            <div class="who">
              <span class="name">
                <strong>{p.name}</strong>
                {#if p.state !== 'ok'}
                  <Badge tone={p.state === 'off' ? 'neutral' : 'warning'}>
                    {t(`wifi.pw.state.${p.state}`)}
                  </Badge>
                {/if}
              </span>
              <span class="muted small">{t('wifi.pw.leads', { ssid: p.ssid, net: netName(p.to) })}</span>
              {#if p.state !== 'ok' && p.state !== 'off'}
                <span class="small">{t(`wifi.pw.fix.${p.state}`)}</span>
              {/if}
            </div>
            <div class="acts">
              {#if p.state !== 'lost'}
                <Button
                  size="sm"
                  icon="qr"
                  disabled={busy}
                  aria-label={t('wifi.pw.showName', { name: p.name })}
                  onclick={() => show(p)}
                >
                  {t('wifi.show')}
                </Button>
              {/if}
              <Button
                size="sm"
                variant="danger-quiet"
                disabled={busy}
                aria-label={t('wifi.pw.revokeName', { name: p.name })}
                onclick={() => open({ kind: 'revoke', pass: p })}
              >
                {t('wifi.pw.revoke')}
              </Button>
            </div>
          </li>
        {/each}
      </ul>
    {/if}
    {#if !s.ready}
      <p>{t('wifi.pw.why.follower')}</p>
    {:else if usable.length}
      <div><Button icon="plus" onclick={openAdd}>{t('wifi.pw.add')}</Button></div>
    {:else}
      <p>{t(`wifi.pw.why.${s.networks[0]?.reason ?? 'none'}`)}</p>
    {/if}
    {#if failure && !dialog}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </div>
</Card>

{#if dialog?.kind === 'add'}
  <Modal
    open
    title={t('wifi.pw.addTitle')}
    description={t('wifi.pw.addLead')}
    {busy}
    width={520}
    onClose={() => (dialog = null)}
  >
    <form id="wifi-pw-form" class="body" onsubmit={add} novalidate>
      <TextField
        label={t('wifi.pw.name')}
        hint={t('wifi.pw.nameHint')}
        bind:value={name}
        error={err('name')}
        maxlength={64}
        autocomplete="off"
      />
      <Select
        label={t('wifi.pw.network')}
        options={s.networks.map((n) => ({
          value: n.section,
          label: n.reason ? t('wifi.pw.networkNo', { ssid: n.ssid }) : n.ssid,
          disabled: !!n.reason,
        }))}
        bind:value={section}
      />
      <Select
        label={t('wifi.pw.to')}
        options={NETS.map((n) => ({
          value: n,
          label: netName(n),
          disabled: !!net?.targets && net.targets[n] !== 'ok',
        }))}
        bind:value={to}
        error={err('to')}
        hint={blocked ? t(`wifi.pw.to.${blocked}`) : undefined}
      />
      <TextField
        label={t('wifi.net.password')}
        hint={t('wifi.pw.keyHint')}
        bind:value={key}
        error={err('key')}
        mono
        autocomplete="off"
        spellcheck="false"
      />
      {#if net}
        <Banner tone={net.wpa2 && !(away && net.roaming) ? 'info' : 'warning'} title={t('wifi.pw.changes')}>
          <ul class="plain">
            {#if !net.wpa2}<li>{t('wifi.pw.change.wpa2', { ssid: net.ssid })}</li>{/if}
            {#if away && net.roaming}<li>{t('wifi.pw.change.roaming')}</li>{/if}
            {#if !net.wpa2 || (away && !net.away)}<li>{t('wifi.pw.change.restart')}</li>{/if}
            {#if net.six}<li>{t('wifi.pw.change.six')}</li>{/if}
            <li>{t('wifi.pw.change.main')}</li>
          </ul>
        </Banner>
      {/if}
      {#if failure}<Banner tone="danger">{failure}</Banner>{/if}
    </form>
    {#snippet footer()}
      <Button onclick={() => (dialog = null)} disabled={busy}>{t('common.cancel')}</Button>
      <Button type="submit" form="wifi-pw-form" variant="primary" disabled={busy}>
        {t('wifi.pw.addGo')}
      </Button>
    {/snippet}
  </Modal>
{:else if dialog?.kind === 'revoke'}
  {const p = $derived(dialog.pass)}
  <Modal
    open
    icon="alert"
    title={t('wifi.pw.confirm.title', { name: p.name })}
    description={t('wifi.pw.confirm.body')}
    {busy}
    onClose={() => (dialog = null)}
  >
    {#if failure}<Banner tone="danger">{failure}</Banner>{/if}
    {#snippet footer()}
      <Button onclick={() => (dialog = null)}>{t('common.cancel')}</Button>
      <Button variant="danger" disabled={busy} onclick={() => revoke(p)}>{t('wifi.pw.revoke')}</Button>
    {/snippet}
  </Modal>
{:else if dialog?.kind === 'show'}
  {const d = $derived(dialog)}
  <Modal
    open
    icon="qr"
    title={t('wifi.pw.showTitle', { name: d.pass.name })}
    description={t('wifi.pw.showLead', { ssid: d.secret.ssid, net: netName(d.pass.to) })}
    width={420}
    onClose={() => (dialog = null)}
  >
    <div class="secret">
      <Qr
        ssid={d.secret.ssid}
        encryption="psk2"
        password={d.secret.password}
        hidden={nets.find((n) => n.ssid === d.secret.ssid)?.hidden}
        label={t('wifi.net.qr', { ssid: d.secret.ssid })}
        size={240}
      />
      <code>{d.secret.password}</code>
    </div>
    {#snippet footer()}
      <Button variant="primary" onclick={() => (dialog = null)}>{t('common.done')}</Button>
    {/snippet}
  </Modal>
{/if}

<style>
  .body {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  ul {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .body > ul > li {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 8px 12px;
    padding: 10px 0;
    border-top: 1px solid var(--border);
  }
  .who {
    flex: 1 1 180px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
    overflow-wrap: anywhere;
  }
  .name,
  .acts {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px 8px;
  }
  .plain {
    list-style: disc;
    padding-left: 18px;
  }
  .secret {
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 16px;
  }
  code {
    font-family: var(--font-mono);
    font-size: 16px;
    overflow-wrap: anywhere;
  }
  p {
    margin: 0;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
  }
</style>
