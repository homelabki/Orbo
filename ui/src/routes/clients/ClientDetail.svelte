<!--
  @component
  One device (#39): rename, fixed IP, block / unblock, bandwidth limit, Wake-on-LAN, its parental schedule,
  usage history, recent activity and "Forget this device". Fixed IP, block and limits are staged into safe
  apply by `orbo.clients` (pending banner, apply with rollback, Keep / Revert); a name changes nothing on the
  network and is saved at once.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, ok, type ApplyStatus, type Result } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import AreaChart from '$lib/components/AreaChart.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import Stat from '$lib/components/Stat.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { href, navigate } from '$lib/router.svelte';
  import { shell } from '$lib/shell/state.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { activeUplinks } from '$lib/uplinks';
  import { toast } from '$lib/toast.svelte';
  import {
    WEEK,
    eventText,
    fieldText,
    fieldsOf,
    ordinal,
    parseMac,
    pendingParts,
    sparseLabels,
    stageError,
    uciText,
    usageDays,
    weekBlocks,
    when,
  } from './detail';
  import {
    SpeedMeter,
    connectionLabel,
    formatBytes,
    mbps,
    networkLabel,
    networkOf,
    networkRole,
    signalLevel,
    type Speed,
  } from './model';

  let { mac: raw }: { mac: string } = $props();
  const mac = $derived(parseMac(raw));

  const client = resource(
    async () =>
      mac
        ? backend.clients.get(mac)
        : { ok: false as const, error: { kind: 'not-found' as const, message: raw } },
    { poll: 5000 },
  );
  const traffic = resource(() => backend.traffic.summary({ limit: 0 }), { poll: 10_000, connection: null });
  const ports = resource(() => backend.ports.list(), { poll: 30_000, connection: null });
  const all = resource(() => backend.clients.list(), { poll: 60_000, connection: null });
  const parental = resource(() => backend.parental.status(), { poll: 30_000, connection: null });
  const wan = resource(() => backend.wan.status(), { poll: 60_000, connection: null });
  const dhcp = resource(() => backend.uci.get('dhcp'), { connection: null });
  let range = $state<7 | 30>(7);
  const history = resource(
    async () =>
      mac ? backend.traffic.series({ scope: 'client', id: mac, range: '30d', step: 86400 }) : ok(null),
    { poll: 300_000, connection: null },
  );
  const activity = resource(
    async () => (mac ? backend.events.list({ client: mac, limit: 6 }) : ok({ events: [], more: false })),
    { poll: 60_000, connection: null },
  );

  const c = $derived(client.data);
  const notFound = $derived(!mac || (client.error?.kind === 'not-found' && !c));

  // Reload what the router enforces after every safe-apply step, and the staged changes.
  let seen: string | null = null;
  $effect(() => {
    const s = apply.status;
    const k = `${s?.state}:${s?.changes}:${s?.last?.outcome}@${s?.last?.at}`;
    untrack(() => {
      if (seen !== null && k !== seen) {
        void client.reload();
        void dhcp.reload();
        void parental.reload();
      }
      if (s?.state === 'staged') void apply.loadChanges();
      seen = k;
    });
  });
  const pending = $derived(c ? pendingParts(apply.state === 'staged' ? apply.changes : null, c) : null);

  $effect(() => {
    shell.title = c?.name ?? (mac || raw);
  });

  // ── speed and usage ──
  const meter = new SpeedMeter();
  let speed = $state.raw<Speed | undefined>(undefined);
  $effect(() => {
    const x = client.data;
    if (x) speed = meter.update([x], traffic.data, Date.now() / 1000).get(x.mac);
  });
  const ranked = $derived(
    traffic.data?.clients
      ?.map((x) => ({ id: (x.mac ?? x.id).toUpperCase(), bytes: x.day.down + x.day.up }))
      .sort((a, b) => b.bytes - a.bytes) ?? [],
  );
  const rank = $derived(c ? ranked.findIndex((x) => x.id === c.mac) : -1);
  const usage24 = $derived(rank >= 0 ? ranked[rank]!.bytes : undefined);

  // ── rename ──
  let name = $state('');
  let nameError = $state<string | undefined>();
  let renaming = $state(false);
  let nameFor = '';
  $effect(() => {
    const x = client.data;
    if (x && x.mac !== nameFor) {
      nameFor = x.mac;
      name = x.custom_name ?? x.name;
    }
  });
  async function rename() {
    if (!c) return;
    renaming = true;
    nameError = undefined;
    const r = await backend.clients.rename(c.mac, name.trim());
    renaming = false;
    if (r.ok) {
      name = r.data.custom_name ?? r.data.name;
      toast({ title: t('clients.detail.renamed', { name: r.data.name }), tone: 'success' });
      void client.reload();
    } else nameError = fieldText('name', fieldsOf(r).name) ?? stageError(r) ?? undefined;
  }

  // ── fixed IP, limits: drafts follow the router until the user edits them ──
  let fixedOn = $state(false);
  let fixedIp = $state('');
  let limitOn = $state(false);
  let down = $state('');
  let up = $state('');
  let draftFor = $state('');
  let fixedDirty = $state(false);
  let limitDirty = $state(false);
  $effect(() => {
    const x = client.data;
    if (!x) return;
    untrack(() => {
      const fresh = draftFor !== x.mac;
      if (fresh || (!fixedDirty && !pending?.fixed)) {
        fixedOn = !!x.fixed_ip;
        fixedIp = x.fixed_ip ?? x.ipv4 ?? '';
      }
      if (fresh || (!limitDirty && !pending?.limit)) {
        limitOn = !!(x.limits?.down || x.limits?.up);
        down = x.limits?.down ? String(x.limits.down / 1000) : '';
        up = x.limits?.up ? String(x.limits.up / 1000) : '';
      }
      draftFor = x.mac;
    });
  });

  let busy = $state<'fixed' | 'block' | 'limit' | 'wake' | 'forget' | null>(null);
  let fixedErr = $state<string | undefined>();
  let limitErr = $state<{ down?: string; up?: string; form?: string }>({});
  let accessErr = $state<string | null>(null);

  async function afterStage(r: Result<ApplyStatus>) {
    if (r.ok) {
      await apply.refresh();
      await apply.loadChanges();
    }
  }

  async function saveFixed() {
    if (!c) return;
    busy = 'fixed';
    fixedErr = undefined;
    const ip = fixedOn ? fixedIp.trim() : null;
    const label = ip
      ? t('clients.label.fixed', { ip, name: c.name })
      : t('clients.label.fixedOff', { name: c.name });
    const r = await backend.clients.setFixedIp(c.mac, ip, label);
    busy = null;
    await afterStage(r);
    if (r.ok) fixedDirty = false;
    else fixedErr = fieldText('ip', fieldsOf(r).ip) ?? stageError(r) ?? undefined;
  }

  const kbit = (s: string) => {
    const n = Number(s.trim().replace(',', '.'));
    return s.trim() === '' ? 0 : Number.isFinite(n) && n >= 0 ? Math.round(n * 1000) : NaN;
  };
  async function saveLimit() {
    if (!c) return;
    const d = limitOn ? kbit(down) : 0;
    const u = limitOn ? kbit(up) : 0;
    limitErr = {
      ...(Number.isNaN(d) ? { down: t('clients.err.down.bad-value') } : {}),
      ...(Number.isNaN(u) ? { up: t('clients.err.up.bad-value') } : {}),
    };
    if (limitErr.down || limitErr.up) return;
    if (limitOn && !d && !u) {
      limitErr = { form: t('clients.detail.limit.none') };
      return;
    }
    busy = 'limit';
    const label =
      d || u
        ? t('clients.label.limit', { name: c.name, down: d ? d / 1000 : '—', up: u ? u / 1000 : '—' })
        : t('clients.label.limitOff', { name: c.name });
    const r = await backend.clients.setLimits(c.mac, { down: d, up: u }, label);
    busy = null;
    await afterStage(r);
    const f = fieldsOf(r);
    if (r.ok) limitDirty = false;
    else
      limitErr = {
        ...(f.down ? { down: fieldText('down', f.down) } : {}),
        ...(f.up ? { up: fieldText('up', f.up) } : {}),
        ...(f.mac ? { form: fieldText('mac', f.mac) } : {}),
        ...(!f.down && !f.up && !f.mac ? { form: stageError(r) ?? undefined } : {}),
      };
  }

  async function toggleBlock() {
    if (!c) return;
    busy = 'block';
    accessErr = null;
    const r = c.blocked
      ? await backend.clients.unblock(c.mac, t('clients.label.unblock', { name: c.name }))
      : await backend.clients.block(c.mac, t('clients.label.block', { name: c.name }));
    busy = null;
    await afterStage(r);
    if (!r.ok) accessErr = fieldText('mac', fieldsOf(r).mac) ?? stageError(r);
  }

  // ── Wake-on-LAN ──
  const onWifi = $derived(!!c?.online && c.connection.type === 'wifi');
  async function wake() {
    if (!c) return;
    busy = 'wake';
    const r = await backend.clients.wake(c.mac);
    busy = null;
    if (r.ok) toast({ title: t('clients.detail.wol.sent', { name: c.name }), tone: 'success' });
    else toast({ title: t('clients.detail.wol.failed'), body: stageError(r) ?? undefined, tone: 'danger' });
  }

  // ── forget ──
  let forgetOpen = $state(false);
  let forgetErr = $state<string | null>(null);
  async function forget() {
    if (!c) return;
    busy = 'forget';
    forgetErr = null;
    const label = t('clients.label.forget', { name: c.name });
    const steps: (() => Promise<Result<unknown>>)[] = [];
    if (c.fixed_ip) steps.push(() => backend.clients.setFixedIp(c.mac, null, label));
    if (c.limits?.down || c.limits?.up)
      steps.push(() => backend.clients.setLimits(c.mac, { down: 0, up: 0 }, label));
    if (c.custom_name) steps.push(() => backend.clients.rename(c.mac, ''));
    for (const s of steps) {
      const r = await s();
      if (!r.ok) {
        forgetErr = stageError(r as Result<ApplyStatus>) ?? r.error.message;
        busy = null;
        await apply.refresh();
        return;
      }
    }
    busy = null;
    await apply.refresh();
    forgetOpen = false;
    toast({ title: t('clients.detail.forgot', { name: c.name }), tone: 'success' });
    navigate('/clients');
  }

  // ── derived view data ──
  const group = $derived(c ? parental.data?.groups.find((g) => g.macs.includes(c.mac)) : undefined);
  const others = $derived(
    group && c
      ? group.macs
          .filter((m) => m !== c.mac)
          .map(
            (m) =>
              all.data?.find((x) => x.mac === m)?.name ??
              parental.data?.devices.find((d) => d.mac === m)?.name ??
              m,
          )
      : [],
  );
  const pausedNow = $derived(!!c && !!parental.data?.blocked.includes(c.mac));
  const blocks = $derived(group ? weekBlocks(group) : null);
  const clock = (ts: number) =>
    new Date(ts * 1000).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', hour12: false });
  const accessLine = $derived.by(() => {
    if (!c) return '';
    if (c.blocked) return t('clients.detail.access.blockedLine');
    const st = group?.state;
    if (pausedNow && st?.until) return t('clients.detail.access.pausedUntil', { time: clock(st.until) });
    if (pausedNow) return t('clients.detail.access.paused');
    if (st?.next_pause) return t('clients.detail.access.next', { time: clock(st.next_pause) });
    return t('clients.detail.access.always');
  });

  // The uplink carrying the traffic (one Internet outside dual WAN, #217), with a measured speed.
  const uplink = $derived(wan.data ? activeUplinks(wan.data).find((u) => u.speed) : undefined);
  const usage = $derived(history.data ? usageDays(history.data, range) : null);
  const usageLine = $derived(
    usage
      ? [
          t('clients.detail.usage.total', {
            days: range,
            down: formatBytes(usage.totalDown),
            up: formatBytes(usage.totalUp),
          }),
          usage.busiest ? t('clients.detail.usage.busiest', { day: usage.busiest }) : '',
        ]
          .filter(Boolean)
          .join(' ')
      : '',
  );
  const scheduleText = $derived.by(() => {
    if (!group) return '';
    const on = group.schedules.filter((s) => s.enabled);
    if (!on.length) return t('clients.detail.schedule.none');
    return on
      .map((s) =>
        t('clients.detail.schedule.line', {
          name: s.name,
          start: s.start,
          stop: s.stop,
          days: s.days.map((d) => t(`clients.day.${d}`)).join(', '),
        }),
      )
      .join(' ');
  });
  const pct = (a: number, b: number) =>
    `left: ${((a / 24) * 100).toFixed(2)}%; width: ${(((b - a) / 24) * 100).toFixed(2)}%;`;
  const hostSection = $derived(
    c && dhcp.data
      ? Object.values(dhcp.data).find(
          (s) =>
            s['.type'] === 'host' &&
            (s['.name'] === c.sections.host ||
              String(s.mac ?? '')
                .toUpperCase()
                .includes(c.mac)),
        )
      : undefined,
  );
  const now = $derived(traffic.data?.now ?? Math.floor(Date.now() / 1000));
  const sigLevel = $derived(
    c?.connection.type === 'wifi' && c.connection.signal !== undefined
      ? signalLevel(c.connection.signal)
      : null,
  );
</script>

{#if notFound}
  <EmptyState
    icon="clients"
    title={t('clients.detail.notFound.title')}
    body={t('clients.detail.notFound.body')}
  >
    {#snippet action()}
      <Button href={href('/clients')}>{t('clients.detail.back')}</Button>
    {/snippet}
  </EmptyState>
{:else if client.status === 'loading'}
  <LoadingSkeleton shape="card" what={t('clients.detail.what')} />
{:else if client.error && !c}
  <ErrorBanner error={client.error} what={t('clients.detail.what')} onRetry={client.reload} />
{:else if c}
  {#if client.error}
    <ErrorBanner
      error={client.error}
      what={t('clients.detail.what')}
      onRetry={client.reload}
      at={client.failedAt}
    />
  {/if}
  <nav aria-label={t('clients.detail.breadcrumb')} class="crumbs">
    <ol>
      <li><a href={href('/clients')}>{t('nav.clients')}</a></li>
      <li aria-hidden="true" class="muted">›</li>
      <li aria-current="page">{c.name}</li>
    </ol>
  </nav>

  <section class="device" aria-label={t('clients.detail.device')}>
    <div class="top">
      <span class={['avatar', c.blocked && 'blocked']}>
        <Icon
          name={networkOf(c) === 'iot'
            ? 'smart-home'
            : networkOf(c) === 'guest'
              ? 'guest'
              : c.connection.type === 'wired'
                ? 'lan'
                : 'clients'}
          size={26}
        />
      </span>
      <form
        class="rename"
        onsubmit={(e) => {
          e.preventDefault();
          void rename();
        }}
      >
        <TextField
          label={t('clients.detail.name')}
          bind:value={name}
          error={nameError}
          maxlength={64}
          class="name-field"
          placeholder={c.hostname ?? c.vendor ?? c.mac}
        />
        <Button type="submit" disabled={renaming || name.trim() === (c.custom_name ?? '')}>
          {t('clients.detail.rename')}
        </Button>
      </form>
      <span class="badges">
        {#if c.blocked}<Badge tone="danger">{t('clients.badge.blocked')}</Badge>
        {:else if c.online}<Badge tone="success">{t('clients.detail.online')}</Badge>
        {:else}<Badge tone="neutral">{t('clients.conn.offline')}</Badge>{/if}
        <RoleTag role={networkRole(networkOf(c))}>
          {networkLabel({ network: networkOf(c), networkName: c.network })}
        </RoleTag>
        {#if c.random_mac}<span class="muted small">{t('clients.detail.private')}</span>{/if}
      </span>
      <div class="stats">
        <Stat
          label={t('clients.detail.speed')}
          value={speed ? t('clients.mbpsValue', { n: mbps(speed.down) }) : '—'}
          sub={speed ? `↑ ${t('clients.mbpsValue', { n: mbps(speed.up) })}` : undefined}
        />
        <Stat
          label={t('clients.col.usage')}
          value={usage24 !== undefined ? formatBytes(usage24) : '—'}
          sub={rank >= 0 && usage24 ? t('clients.detail.rank', { rank: ordinal(rank + 1) }) : undefined}
        />
      </div>
    </div>
    <dl class="facts">
      <div>
        <dt>{t('clients.detail.via')}</dt>
        <dd>{connectionLabel(c, ports.data)}</dd>
      </div>
      <div>
        <dt>{t('clients.col.signal')}</dt>
        <dd class={sigLevel ?? 'muted'}>
          {#if c.connection.type === 'wifi' && c.connection.signal !== undefined}
            {t('clients.detail.signalValue', {
              n: c.connection.signal,
              level: t(`clients.detail.level.${sigLevel}`),
            })}
          {:else if c.connection.type === 'wired'}{t('clients.wired')}{:else}—{/if}
        </dd>
      </div>
      <div>
        <dt>{t('clients.colname.ip')}</dt>
        <dd class="num">{c.ipv4 ?? '—'}</dd>
      </div>
      <div>
        <dt>{t('clients.colname.mac')}</dt>
        <dd class="mono">{c.mac}</dd>
      </div>
      <div>
        <dt>{t('clients.csv.vendor')}</dt>
        <dd>{c.vendor ?? (c.random_mac ? t('clients.detail.privateShort') : '—')}</dd>
      </div>
      <div>
        <dt>{t('clients.detail.firstSeen')}</dt>
        <dd>
          {c.first_seen
            ? new Date(c.first_seen * 1000).toLocaleDateString(undefined, {
                day: 'numeric',
                month: 'short',
                year: 'numeric',
              })
            : '—'}
        </dd>
      </div>
    </dl>
  </section>

  <div class="grid">
    <!-- Fixed IP -->
    <div class="third" id="client-fixed-ip">
      <Card title={t('clients.detail.fixed.title')}>
        {#snippet action()}
          {#if pending?.fixed}<Badge tone="warning">{t('clients.detail.pending')}</Badge>{/if}
        {/snippet}
        <form
          class="stack"
          onsubmit={(e) => {
            e.preventDefault();
            void saveFixed();
          }}
        >
          <Toggle
            label={t('clients.detail.fixed.toggle')}
            description={t('clients.detail.fixed.desc')}
            bind:checked={fixedOn}
            onchange={() => (fixedDirty = true)}
          />
          {#if fixedOn}
            <TextField
              label={t('clients.colname.ip')}
              bind:value={fixedIp}
              oninput={() => (fixedDirty = true)}
              mono
              inputmode="decimal"
              error={fixedErr}
              hint={t('clients.detail.fixed.hint')}
            />
          {:else if fixedErr}
            <p class="error" role="alert">{fixedErr}</p>
          {/if}
          <div class="row">
            <Button type="submit" variant="primary" disabled={busy === 'fixed' || !fixedDirty}>
              {t('clients.detail.save')}
            </Button>
          </div>
          {#if hostSection}
            <details>
              <summary>{t('clients.detail.advanced')}</summary>
              <pre>/etc/config/dhcp
{uciText(hostSection)}</pre>
            </details>
          {/if}
        </form>
      </Card>
    </div>

    <!-- Access -->
    <div class="third" id="client-access">
      <Card title={t('clients.detail.access.title')}>
        {#snippet action()}
          {#if pending?.block}<Badge tone="warning">{t('clients.detail.pending')}</Badge>{/if}
        {/snippet}
        <div class="row between">
          <span class="col">
            <strong>
              {c.blocked
                ? t('clients.detail.access.blocked')
                : pausedNow
                  ? t('clients.detail.access.pausedTitle')
                  : t('clients.detail.access.allowed')}
            </strong>
            <span class="muted small">{accessLine}</span>
          </span>
          {#if c.blocked}<Badge tone="danger">{t('clients.badge.blocked')}</Badge>
          {:else if pausedNow}<Badge tone="warning">{t('clients.detail.access.pausedBadge')}</Badge>
          {:else}<Badge tone="success">{t('clients.detail.access.allowedBadge')}</Badge>{/if}
        </div>
        <div>
          <Button
            variant={c.blocked ? 'secondary' : 'danger-quiet'}
            icon={c.blocked ? 'check' : 'pause'}
            onclick={toggleBlock}
            disabled={busy === 'block' || !!pending?.block}
          >
            {c.blocked ? t('clients.detail.unblock') : t('clients.detail.block')}
          </Button>
        </div>
        {#if accessErr}<p class="error" role="alert">{accessErr}</p>{/if}
        {#if group}
          <div class="note">
            <span class="accent"><Icon name="parental" size={20} /></span>
            <span class="small">
              {others.length
                ? t('clients.detail.group.with', { group: group.name, others: others.join(', ') })
                : t('clients.detail.group.alone', { group: group.name })}
            </span>
          </div>
        {/if}
        <a href={href('/parental')} class="link small">
          {t('clients.detail.parental')}
          <Icon name="chevron-right" size={14} />
        </a>
      </Card>
    </div>

    <!-- Bandwidth limit -->
    <div class="third" id="client-limit">
      <Card title={t('clients.detail.limit.title')}>
        {#snippet action()}
          {#if pending?.limit}<Badge tone="warning">{t('clients.detail.pending')}</Badge>{/if}
        {/snippet}
        <form
          class="stack"
          onsubmit={(e) => {
            e.preventDefault();
            void saveLimit();
          }}
        >
          <Toggle
            label={t('clients.detail.limit.toggle')}
            description={t('clients.detail.limit.desc')}
            bind:checked={limitOn}
            onchange={() => (limitDirty = true)}
          />
          {#if limitOn}
            <div class="two">
              <TextField
                label={t('clients.detail.limit.down')}
                bind:value={down}
                oninput={() => (limitDirty = true)}
                suffix="Mbps"
                icon="arrow-down"
                inputmode="decimal"
                error={limitErr.down}
              />
              <TextField
                label={t('clients.detail.limit.up')}
                bind:value={up}
                oninput={() => (limitDirty = true)}
                suffix="Mbps"
                icon="arrow-up"
                inputmode="decimal"
                error={limitErr.up}
              />
            </div>
          {/if}
          {#if limitErr.form}<p class="error" role="alert">{limitErr.form}</p>{/if}
          <span class="muted tiny">
            {uplink?.speed
              ? t('clients.detail.limit.line', {
                  down: Math.round(uplink.speed.down / 1e6),
                  up: Math.round(uplink.speed.up / 1e6),
                  name: uplink.name || t(`internet.uplink.${uplink.interface}`),
                })
              : t('clients.detail.limit.lineNoSpeed')}
          </span>
          <div class="row">
            <Button type="submit" variant="primary" disabled={busy === 'limit' || !limitDirty}>
              {t('clients.detail.save')}
            </Button>
          </div>
        </form>
      </Card>
    </div>

    <!-- Schedule -->
    <div class="half">
      <Card
        title={t('clients.detail.schedule.title')}
        meta={group ? t('clients.detail.schedule.from', { group: group.name }) : undefined}
      >
        {#if group && blocks}
          <p class="small m0">{scheduleText}</p>
          <div class="week" role="img" aria-label={t('clients.detail.schedule.aria', { text: scheduleText })}>
            {#each WEEK as d (d)}
              <div class="day">
                <span class="dname">{t(`clients.day.${d}`)}</span>
                <span class="track">
                  {#each blocks[d] as b, i (i)}<span class="off" style={pct(b[0], b[1])}></span>{/each}
                </span>
              </div>
            {/each}
            <div class="day">
              <span class="dname"></span>
              <span class="ticks num muted">
                <span>00:00</span><span>06:00</span><span>12:00</span><span>18:00</span><span>24:00</span>
              </span>
            </div>
          </div>
          <div class="row tiny">
            <span class="sw offsw"></span><span>{t('clients.detail.schedule.offline')}</span>
            <span class="sw onsw"></span><span>{t('clients.detail.schedule.online')}</span>
            <a href={href('/parental')} class="push">{t('clients.detail.schedule.edit')}</a>
          </div>
        {:else}
          <p class="muted small m0">{t('clients.detail.schedule.noGroup')}</p>
          <div><Button href={href('/parental')}>{t('clients.detail.parental')}</Button></div>
        {/if}
      </Card>
    </div>

    <!-- Usage history -->
    <div class="half">
      <Card title={t('clients.detail.usage.title')}>
        <div class="row between">
          <span class="muted small">{t('clients.detail.usage.sub')}</span>
          <div class="seg" role="group" aria-label={t('clients.detail.usage.range')}>
            <button type="button" aria-pressed={range === 7} onclick={() => (range = 7)}>
              {t('clients.detail.usage.d7')}
            </button>
            <button type="button" aria-pressed={range === 30} onclick={() => (range = 30)}>
              {t('clients.detail.usage.d30')}
            </button>
          </div>
        </div>
        {#if usage}
          <AreaChart
            label={t('clients.detail.usage.aria', { name: c.name, days: range })}
            height={170}
            series={[
              {
                name: t('clients.detail.usage.down'),
                values: usage.down,
                current: t('clients.detail.usage.today', { v: formatBytes(history.data!.down.at(-1) ?? 0) }),
              },
              {
                name: t('clients.detail.usage.up'),
                values: usage.up,
                current: t('clients.detail.usage.today', { v: formatBytes(history.data!.up.at(-1) ?? 0) }),
              },
            ]}
            xLabels={sparseLabels(usage.labels)}
          />
          <span class="muted tiny">
            {usageLine}
          </span>
        {:else if history.error}
          <p class="muted small m0">{t('clients.detail.usage.none')}</p>
        {:else}
          <LoadingSkeleton shape="card" what={t('clients.detail.usage.title')} />
        {/if}
      </Card>
    </div>

    <!-- Wake-on-LAN -->
    <div class="third">
      <Card title={t('clients.detail.wol.title')}>
        <p class="small m0">{t('clients.detail.wol.text')}</p>
        <div>
          <Button
            icon="power"
            disabled={onWifi || busy === 'wake'}
            aria-describedby="wol-hint"
            onclick={wake}
          >
            {t('clients.detail.wol.button')}
          </Button>
        </div>
        <span id="wol-hint" class="muted tiny">
          {onWifi ? t('clients.detail.wol.wifi', { name: c.name }) : t('clients.detail.wol.hint')}
        </span>
      </Card>
    </div>

    <!-- Recent activity -->
    <div class="twothirds">
      <Card title={t('clients.detail.activity.title')}>
        {#snippet action()}
          <Button variant="ghost" size="sm" href={href('/logs')}>{t('clients.detail.activity.all')}</Button>
        {/snippet}
        {#if activity.data?.events.length}
          <ul class="acts">
            {#each activity.data.events as e (e.id)}
              <li><span class="num muted when">{when(e.ts, now)}</span><span>{eventText(e)}</span></li>
            {/each}
          </ul>
        {:else}
          <p class="muted small m0">{t('clients.detail.activity.none')}</p>
        {/if}
      </Card>
    </div>

    <section class="danger full" aria-labelledby="danger-title">
      <span class="col grow">
        <strong id="danger-title" class="dtitle">{t('clients.detail.danger.title')}</strong>
        <span class="small">{t('clients.detail.danger.text')}</span>
      </span>
      <Button variant="danger" onclick={() => ((forgetOpen = true), (forgetErr = null))}>
        {t('clients.detail.forget')}
      </Button>
    </section>
  </div>

  <Modal
    bind:open={forgetOpen}
    title={t('clients.detail.forgetTitle', { name: c.name })}
    description={t('clients.detail.danger.text')}
    tone="danger"
    icon="alert"
    busy={busy === 'forget'}
    onClose={() => (forgetOpen = false)}
  >
    {#if forgetErr}<p class="error" role="alert">{forgetErr}</p>{/if}
    {#snippet footer()}
      <Button onclick={() => (forgetOpen = false)}>{t('clients.detail.cancel')}</Button>
      <Button variant="danger" onclick={forget} disabled={busy === 'forget'}>
        {t('clients.detail.forget')}
      </Button>
    {/snippet}
  </Modal>
{/if}

<style>
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
  }
  .tiny {
    font-size: 12px;
    line-height: 16px;
  }
  .m0 {
    margin: 0;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .mono {
    font-family: var(--font-mono);
    font-size: 13px;
    font-weight: 500 !important;
  }
  .error {
    margin: 0;
    color: var(--danger);
    font-size: 13px;
  }
  .crumbs ol {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    align-items: center;
    gap: 6px;
    font-size: 13px;
  }
  .crumbs a {
    font-weight: 500;
    text-decoration: none;
  }
  .crumbs [aria-current] {
    font-weight: 600;
  }
  .device {
    display: flex;
    flex-direction: column;
    gap: 18px;
    padding: 20px 24px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
  }
  .top {
    display: flex;
    align-items: flex-end;
    gap: 16px;
    flex-wrap: wrap;
  }
  .avatar {
    width: 56px;
    height: 56px;
    border-radius: 16px;
    background: var(--accent-tint);
    color: var(--accent-ink);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .avatar.blocked {
    background: var(--danger-tint);
    color: var(--danger);
  }
  .rename {
    display: flex;
    align-items: flex-end;
    gap: 8px;
  }
  .rename :global(.name-field) {
    width: 280px;
    max-width: 100%;
  }
  .badges {
    display: flex;
    align-items: center;
    gap: 8px;
    min-height: 40px;
    flex-wrap: wrap;
  }
  .stats {
    margin-left: auto;
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 150px));
    gap: 8px;
  }
  .facts {
    margin: 0;
    display: grid;
    grid-template-columns: repeat(6, minmax(0, 1fr));
    gap: 12px 20px;
  }
  .facts dt {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
  .facts dd {
    margin: 2px 0 0;
    font-size: 14px;
    font-weight: 600;
    overflow-wrap: anywhere;
  }
  .good {
    color: var(--success);
  }
  .fair {
    color: var(--warning);
  }
  .weak {
    color: var(--danger);
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(12, minmax(0, 1fr));
    gap: 16px;
    align-items: start;
  }
  .grid > * {
    grid-column: span 12;
    min-width: 0;
  }
  @media (min-width: 1100px) {
    .third {
      grid-column: span 4;
    }
    .half {
      grid-column: span 6;
    }
    .twothirds {
      grid-column: span 8;
    }
  }
  @media (min-width: 700px) and (max-width: 1099.98px) {
    .third,
    .half {
      grid-column: span 6;
    }
  }
  .stack {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .row {
    display: flex;
    align-items: center;
    gap: 8px;
    flex-wrap: wrap;
  }
  .between {
    justify-content: space-between;
  }
  .col {
    display: flex;
    flex-direction: column;
  }
  .grow {
    flex: 1 1 400px;
  }
  .two {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 12px;
  }
  .note {
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
  }
  .accent {
    color: var(--accent-ink);
    display: flex;
  }
  .link {
    display: inline-flex;
    align-items: center;
    gap: 2px;
    font-weight: 500;
  }
  details summary {
    cursor: pointer;
    font-size: 13px;
    font-weight: 600;
  }
  pre {
    margin: 8px 0 0;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-family: var(--font-mono);
    font-size: 12px;
    white-space: pre-wrap;
  }
  .week {
    display: flex;
    flex-direction: column;
    gap: 5px;
  }
  .day {
    display: flex;
    align-items: center;
    gap: 10px;
  }
  .dname {
    width: 32px;
    font-size: 12px;
    font-weight: 600;
  }
  .track {
    position: relative;
    flex: 1;
    height: 18px;
    background: var(--surface-sunken);
    border-radius: 5px;
  }
  .off {
    position: absolute;
    top: 0;
    bottom: 0;
    background: var(--accent);
    border-radius: 4px;
  }
  .ticks {
    flex: 1;
    display: flex;
    justify-content: space-between;
    font-size: 11px;
  }
  .sw {
    width: 14px;
    height: 10px;
    border-radius: 3px;
  }
  .offsw {
    background: var(--accent);
  }
  .onsw {
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    margin-left: 8px;
  }
  .push {
    margin-left: auto;
    font-weight: 500;
  }
  .seg {
    display: inline-flex;
    padding: 3px;
    gap: 2px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .seg button {
    height: 28px;
    padding: 0 12px;
    border: 0;
    border-radius: 6px;
    background: transparent;
    font: inherit;
    font-weight: 600;
    font-size: 12px;
    color: var(--ink-muted);
    cursor: pointer;
  }
  @media (pointer: coarse) {
    .seg button {
      height: 40px;
    }
  }
  .seg button[aria-pressed='true'] {
    background: var(--surface);
    color: var(--ink);
    box-shadow: var(--shadow-1);
  }
  .acts {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .acts li {
    display: flex;
    gap: 12px;
    padding: 9px 0;
    border-bottom: 1px solid var(--border);
    font-size: 13px;
    line-height: 18px;
  }
  .acts li:last-child {
    border-bottom: 0;
  }
  .when {
    width: 74px;
    flex-shrink: 0;
  }
  .danger {
    display: flex;
    align-items: center;
    gap: 16px;
    flex-wrap: wrap;
    padding: 16px 20px;
    background: var(--surface);
    border: 1px solid var(--danger);
    border-radius: var(--radius-lg);
  }
  .dtitle {
    color: var(--danger);
  }
  @media (max-width: 899.98px) {
    .facts {
      grid-template-columns: repeat(2, minmax(0, 1fr));
    }
    .stats {
      margin-left: 0;
      width: 100%;
      grid-template-columns: repeat(2, minmax(0, 1fr));
    }
  }
  @media (max-width: 639.98px) {
    .device {
      padding: 16px;
    }
    .rename {
      width: 100%;
    }
    .rename :global(.name-field) {
      flex: 1;
      width: auto;
    }
    .seg button {
      height: var(--touch-target);
    }
    .crumbs a {
      display: inline-flex;
      align-items: center;
      min-height: var(--touch-target);
    }
  }
</style>
