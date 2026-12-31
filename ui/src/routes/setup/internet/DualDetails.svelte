<!--
  Internet › Dual WAN details (#27, board W4b), the second page of the Internet step in "Two connections"
  mode: failover or load balancing, which line comes first (or the share of each), the health checks
  (ping targets, interval, missed checks) and an optional Wi-Fi backup (`WwanPicker` with `backup`).
  Edits a `WizardDual` whose wired members are kept in the user's order; `dualFor` turns it into metrics.
-->
<script lang="ts">
  import { tick } from 'svelte';
  import type { PortInfo, WanStatus, WizardDual, WizardWwan } from '$api';
  import { t } from '$i18n';
  import type { IconName } from '$lib/icons';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { KNOWN_TARGETS, MAX_TARGETS, isIpv4, wiredOrder, type WiredId } from './plan';
  import WwanPicker from './WwanPicker.svelte';

  interface Props {
    dual: WizardDual;
    wwan: WizardWwan | undefined;
    names: Record<WiredId, string>;
    ports: Partial<Record<WiredId, PortInfo>>;
    live: WanStatus[];
    err: (field: string) => string | undefined;
    fieldId: (field: string) => string;
    onChange: (d: WizardDual) => void;
    onWwan: (w: WizardWwan) => void;
  }

  let { dual, wwan, names, ports, live, err, fieldId, onChange, onWwan }: Props = $props();

  const uid = $props.id();
  const POLICIES: { id: WizardDual['policy']; icon: IconName }[] = [
    { id: 'failover', icon: 'backup' },
    { id: 'balance', icon: 'traffic' },
  ];

  const order = $derived(wiredOrder(dual));
  const weightOf = (id: WiredId) => dual.members.find((m) => m.interface === id)?.weight ?? 1;
  const indexOf = (id: WiredId) => dual.members.findIndex((m) => m.interface === id);
  const first = $derived(names[order[0]!]);
  const second = $derived(names[order[1]!]);
  let adding = $state(false);
  let target = $state('');
  let targetError = $state<string | undefined>();

  function setPolicy(policy: WizardDual['policy']) {
    onChange({ ...dual, policy });
  }
  function onPolicyKey(e: KeyboardEvent) {
    if (!['ArrowRight', 'ArrowDown', 'ArrowLeft', 'ArrowUp'].includes(e.key)) return;
    e.preventDefault();
    const n = dual.policy === 'failover' ? 'balance' : 'failover';
    setPolicy(n);
    void tick().then(() => document.getElementById(`${uid}-policy-${n}`)?.focus());
  }

  /** Swap the two lines; the wired members are rewritten in the new order (metrics 1, 2). */
  async function move(id: WiredId, by: -1 | 1) {
    const i = order.indexOf(id);
    const j = i + by;
    if (j < 0 || j >= order.length) return;
    const next = [...order];
    [next[i], next[j]] = [next[j]!, next[i]!];
    onChange({
      ...dual,
      members: next.map((m, k) => ({ interface: m, metric: k + 1, weight: weightOf(m) })),
    });
    // The button that was pressed may now be disabled (top or bottom): keep the focus on this line.
    await tick();
    const btn = document.getElementById(`${uid}-${by < 0 ? 'up' : 'down'}-${id}`) as HTMLButtonElement | null;
    (btn && !btn.disabled ? btn : document.getElementById(`${uid}-${by < 0 ? 'down' : 'up'}-${id}`))?.focus();
  }

  function setWeight(id: WiredId, raw: string) {
    const n = raw.trim() === '' ? Number.NaN : Number(raw);
    onChange({
      ...dual,
      members: dual.members.map((m) => (m.interface === id ? { ...m, weight: n } : m)),
    });
  }

  function num(raw: string): number {
    return raw.trim() === '' ? Number.NaN : Number(raw);
  }

  function removeTarget(i: number) {
    onChange({ ...dual, track_ip: dual.track_ip.filter((_, k) => k !== i) });
    void tick().then(() =>
      (
        document.getElementById(`${uid}-rm-${Math.min(i, dual.track_ip.length - 1)}`) ??
        document.getElementById(`${uid}-add`)
      )?.focus(),
    );
  }

  async function openAdd() {
    adding = true;
    target = '';
    targetError = undefined;
    await tick();
    document.getElementById(`${uid}-target`)?.focus();
  }

  function addTarget() {
    const ip = target.trim();
    if (!isIpv4(ip)) {
      targetError = t('setup.internet.dual.target.bad');
      return;
    }
    if (dual.track_ip.includes(ip)) {
      targetError = t('setup.internet.dual.target.dup');
      return;
    }
    onChange({ ...dual, track_ip: [...dual.track_ip, ip] });
    adding = false;
    void tick().then(() => document.getElementById(`${uid}-add`)?.focus());
  }

  function sub(id: WiredId): string {
    const p = ports[id];
    const st = live.find((u) => u.interface === id);
    const mbps = (b: number) => Math.round(b / 1e6);
    return [
      p ? t('ports.port', { label: p.label }) : t('setup.internet.noPort'),
      st?.speed && t('setup.internet.dual.speed', { down: mbps(st.speed.down), up: mbps(st.speed.up) }),
      st?.mwan3 === 'standby' && t('setup.internet.dual.standby'),
    ]
      .filter(Boolean)
      .join(' · ');
  }

  const detect = $derived(
    Number.isInteger(dual.interval) && Number.isInteger(dual.down) && dual.interval > 0 && dual.down > 0
      ? t('setup.internet.dual.detect', { n: dual.interval * dual.down })
      : '',
  );
  const targetsErr = $derived(
    err('internet.dual.track_ip') ??
      dual.track_ip.map((_, i) => err(`internet.dual.track_ip.${i}`)).find(Boolean),
  );
</script>

<div class="dual">
  <div class="policies" role="radiogroup" aria-label={t('setup.internet.dual.policy')}>
    {#each POLICIES as p (p.id)}
      <button
        type="button"
        role="radio"
        class="choice"
        id="{uid}-policy-{p.id}"
        aria-checked={dual.policy === p.id}
        tabindex={dual.policy === p.id ? 0 : -1}
        aria-labelledby="{uid}-policy-{p.id}-t"
        aria-describedby="{uid}-policy-{p.id}-d"
        onclick={() => setPolicy(p.id)}
        onkeydown={onPolicyKey}
      >
        <span class="ico" aria-hidden="true"><Icon name={p.icon} size={22} /></span>
        <span class="txt">
          <span class="title" id="{uid}-policy-{p.id}-t">{t(`setup.internet.dual.${p.id}.title`)}</span>
          <span class="sub" id="{uid}-policy-{p.id}-d">
            {p.id === 'failover'
              ? t('setup.internet.dual.failover.text', { first, second })
              : weightOf(order[0]!) === weightOf(order[1]!)
                ? t('setup.internet.dual.balance.even')
                : t('setup.internet.dual.balance.text', {
                    a: weightOf(order[0]!) || '?',
                    b: weightOf(order[1]!) || '?',
                  })}
          </span>
        </span>
      </button>
    {/each}
  </div>

  <div class="cols">
    <section class="panel" aria-label={t('setup.internet.dual.checks')}>
      <div class="group">
        <h2 class="text-heading">
          {t(dual.policy === 'balance' ? 'setup.internet.dual.shareTitle' : 'setup.internet.dual.orderTitle')}
        </h2>
        <ol class="lines">
          {#each order as id, i (id)}
            <li class="line">
              <strong class="n" aria-hidden="true">{dual.policy === 'balance' ? '=' : i + 1}</strong>
              <RoleTag role={id}>{t(`setup.internet.tag.${id}`)}</RoleTag>
              <span class="who">
                <strong>{names[id]}</strong>
                <span class="muted small">{sub(id)}</span>
              </span>
              {#if dual.policy === 'balance'}
                <TextField
                  class="share"
                  label={t('setup.internet.dual.share', { name: names[id] })}
                  id={fieldId(`internet.dual.members.${indexOf(id)}.weight`)}
                  inputmode="numeric"
                  value={Number.isNaN(weightOf(id)) ? '' : String(weightOf(id))}
                  error={err(`internet.dual.members.${indexOf(id)}.weight`)}
                  oninput={(e) => setWeight(id, e.currentTarget.value)}
                />
              {:else}
                <span class="moves">
                  <Button
                    variant="ghost"
                    size="sm"
                    icon="arrow-up"
                    iconOnly
                    id="{uid}-up-{id}"
                    aria-label={t('setup.internet.dual.up', { name: names[id] })}
                    disabled={i === 0}
                    onclick={() => void move(id, -1)}
                  />
                  <Button
                    variant="ghost"
                    size="sm"
                    icon="arrow-down"
                    iconOnly
                    id="{uid}-down-{id}"
                    aria-label={t('setup.internet.dual.down', { name: names[id] })}
                    disabled={i === order.length - 1}
                    onclick={() => void move(id, 1)}
                  />
                </span>
              {/if}
            </li>
          {/each}
        </ol>
      </div>

      <div class="group">
        <h2 class="text-heading">{t('setup.internet.dual.checkTitle')}</h2>
        <span class="text-label" id="{uid}-targets">{t('setup.internet.dual.targets')}</span>
        <div class="chips" id={fieldId('internet.dual.track_ip')} tabindex="-1">
          <!-- The list holds only the targets; the Add button sits next to it (#71). -->
          <div class="items" role="list" aria-labelledby="{uid}-targets">
            {#each dual.track_ip as ip, i (ip)}
              {const known = $derived(KNOWN_TARGETS[ip])}
              <span role="listitem" class={['chip', err(`internet.dual.track_ip.${i}`) && 'bad']}>
                <span class="mono">{ip}</span>
                {#if known}<span class="muted">{t(`setup.internet.dual.target.${known}`)}</span>{/if}
                <button
                  type="button"
                  class="rm"
                  id="{uid}-rm-{i}"
                  aria-label={t('setup.internet.dual.target.remove', { ip })}
                  disabled={dual.track_ip.length <= 1}
                  onclick={() => removeTarget(i)}
                >
                  <Icon name="close" size={14} />
                </button>
              </span>
            {/each}
          </div>
          {#if !adding}
            <Button
              variant="ghost"
              size="sm"
              icon="plus"
              id="{uid}-add"
              disabled={dual.track_ip.length >= MAX_TARGETS}
              onclick={() => void openAdd()}
            >
              {t('setup.internet.dual.target.add')}
            </Button>
          {/if}
        </div>
        {#if adding}
          <div class="add">
            <TextField
              label={t('setup.internet.dual.target.label')}
              id="{uid}-target"
              inputmode="decimal"
              mono
              placeholder="8.8.8.8"
              bind:value={target}
              error={targetError}
              onkeydown={(e) => {
                if (e.key === 'Enter') {
                  e.preventDefault();
                  addTarget();
                } else if (e.key === 'Escape') {
                  adding = false;
                }
              }}
            />
            <span class="add-btns">
              <Button onclick={addTarget}>{t('setup.internet.dual.target.confirm')}</Button>
              <Button variant="ghost" onclick={() => (adding = false)}>{t('common.cancel')}</Button>
            </span>
          </div>
        {/if}
        {#if targetsErr}<p class="error">{targetsErr}</p>{/if}
        <div class="pair">
          <TextField
            label={t('setup.internet.dual.interval')}
            id={fieldId('internet.dual.interval')}
            inputmode="numeric"
            suffix={t('setup.internet.dual.seconds')}
            value={Number.isNaN(dual.interval) ? '' : String(dual.interval)}
            error={err('internet.dual.interval')}
            oninput={(e) => onChange({ ...dual, interval: num(e.currentTarget.value) })}
          />
          <TextField
            label={t('setup.internet.dual.downLabel')}
            id={fieldId('internet.dual.down')}
            inputmode="numeric"
            suffix={t('setup.internet.dual.missed')}
            value={Number.isNaN(dual.down) ? '' : String(dual.down)}
            error={err('internet.dual.down')}
            oninput={(e) => onChange({ ...dual, down: num(e.currentTarget.value) })}
          />
        </div>
        {#if detect}<span class="muted" aria-live="polite">{detect}</span>{/if}
      </div>
    </section>

    <WwanPicker value={wwan} backup {err} {fieldId} onChange={(w) => onWwan({ ...w, backup: true })}>
      {#snippet footer()}
        {#if wwan?.ssid}
          <div class="toggle">
            <Toggle
              label={t('setup.internet.dual.backupToggle')}
              description={t('setup.internet.dual.backupText', { ssid: wwan.ssid, a: first, b: second })}
              checked={wwan.backup}
              onchange={(e) => onWwan({ ...wwan, backup: e.currentTarget.checked })}
            />
          </div>
        {/if}
      {/snippet}
    </WwanPicker>
  </div>
</div>

<style>
  .items {
    display: contents;
  }
  .dual {
    display: flex;
    flex-direction: column;
    gap: 20px;
    min-width: 0;
  }
  .policies {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 12px;
  }
  .choice {
    display: flex;
    align-items: flex-start;
    gap: 12px;
    min-width: 0;
    text-align: left;
    font: inherit;
    color: var(--ink);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    background: var(--surface);
    padding: 16px;
    cursor: pointer;
  }
  .choice:hover {
    border-color: var(--border-strong);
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
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .choice[aria-checked='true'] .ico {
    background: var(--accent);
    color: var(--on-accent);
  }
  .txt {
    display: flex;
    flex-direction: column;
    gap: 3px;
    min-width: 0;
  }
  .title {
    font-weight: 700;
    font-size: 15px;
    line-height: 20px;
  }
  .sub {
    color: var(--ink-muted);
    font-size: 13px;
    line-height: 18px;
  }
  .cols {
    display: grid;
    grid-template-columns: minmax(0, 1fr) minmax(0, 1fr);
    gap: 16px;
    align-items: start;
  }
  .panel {
    display: flex;
    flex-direction: column;
    gap: 16px;
    padding: 20px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
    min-width: 0;
  }
  .group {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  h2 {
    margin: 0;
  }
  .lines {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .line {
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 8px 8px 8px 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    min-width: 0;
  }
  .n {
    width: 22px;
    height: 22px;
    border-radius: 99px;
    background: var(--surface-sunken);
    display: flex;
    align-items: center;
    justify-content: center;
    font-size: 12px;
    flex-shrink: 0;
    font-variant-numeric: tabular-nums;
  }
  .who {
    display: flex;
    flex-direction: column;
    flex: 1;
    min-width: 0;
    overflow-wrap: anywhere;
  }
  .who strong {
    font-size: 14px;
  }
  .moves {
    display: flex;
    gap: 2px;
    flex-shrink: 0;
  }
  .line :global(.share) {
    width: 96px;
    flex-shrink: 0;
  }
  .muted {
    color: var(--ink-muted);
    font-size: 13px;
    line-height: 18px;
  }
  .small {
    font-size: 12px;
    line-height: 16px;
  }
  .mono {
    font-family: var(--font-mono, ui-monospace, monospace);
    font-size: 13px;
  }
  .chips {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
    outline: none;
  }
  .chip {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    height: 32px;
    padding: 0 4px 0 10px;
    border: 1px solid var(--border-strong);
    border-radius: var(--radius-pill);
    background: var(--surface);
  }
  .chip.bad {
    border-color: var(--danger);
  }
  .rm {
    width: 24px;
    height: 24px;
    border: 0;
    border-radius: 99px;
    background: transparent;
    color: var(--ink-muted);
    display: inline-flex;
    align-items: center;
    justify-content: center;
    cursor: pointer;
    padding: 0;
  }
  .rm:hover:not(:disabled) {
    background: var(--surface-sunken);
    color: var(--ink);
  }
  .rm:disabled {
    opacity: 0.4;
    cursor: not-allowed;
  }
  .rm:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 1px;
  }
  .add {
    display: flex;
    align-items: flex-start;
    gap: 8px;
    flex-wrap: wrap;
  }
  .add :global(.field) {
    flex: 1;
    min-width: 160px;
  }
  .add-btns {
    display: flex;
    gap: 4px;
    padding-top: 22px;
  }
  .pair {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 12px;
    margin-top: 4px;
  }
  .error {
    margin: 0;
    color: var(--danger);
    font-size: 12px;
    font-weight: 500;
  }
  .toggle {
    padding-top: 12px;
    border-top: 1px solid var(--border);
  }
  @media (max-width: 1099.98px) {
    .cols {
      grid-template-columns: minmax(0, 1fr);
    }
  }
  @media (max-width: 639.98px) {
    .policies {
      grid-template-columns: minmax(0, 1fr);
      gap: 8px;
    }
    .choice {
      padding: 12px;
    }
    .choice[aria-checked='true'] {
      padding: 11px;
    }
    .panel {
      padding: 16px;
    }
    .pair {
      grid-template-columns: minmax(0, 1fr);
    }
    .chip {
      height: 44px;
    }
    .rm {
      width: 44px;
      height: 44px;
    }
    .add-btns {
      padding-top: 0;
    }
  }
</style>
