<!--
  @component
  The router's ports drawn as its rear panel (always dark, it depicts the device): socket outlined in the role
  color, link LEDs, role tag, speed and "You are here" on the port the browser uses. Ports are listed in
  physical order. With `onSelect` each port is a button whose name reads its whole state; Left/Right/Home/End
  move between ports. Above `DENSE` ports (a switch, #401) the panel is drawn as on a switch: blocks of twelve,
  odd ports on top, the role as an icon in the socket and the rest in the port's tooltip and accessible name.
-->
<script lang="ts" module>
  import type { IconName } from '$lib/icons';
  import type { Role } from './RoleTag.svelte';

  /** More ports than this are drawn as on a switch. */
  export const DENSE = 10;

  /** Role icons, for the sockets of a dense panel and the role choices. */
  export const ROLE_ICON: Record<Role, IconName> = {
    wan: 'internet',
    wan2: 'backup',
    lan: 'home',
    guest: 'guest',
    iot: 'smart-home',
    tv: 'tv',
    trunk: 'topology',
    off: 'power',
  };

  export interface Port {
    label: string;
    role?: Role;
    /** Overrides the role tag text, for example "VLAN 30". */
    roleLabel?: string;
    link?: 'up' | 'down';
    speed?: string;
    /** The speed in two or three characters ("1G"), for a dense panel. */
    short?: string;
    here?: boolean;
    selected?: boolean;
    /** false dims the activity LED on a port that has link. */
    activity?: boolean;
    /** What is plugged in, under the port (dashboard, #312). */
    note?: string;
    /** Extra facts about the port (the main router is behind it, it gives power): an icon, and its words. */
    marks?: { icon: IconName; label: string }[];
  }
</script>

<script lang="ts">
  import { t } from '$i18n';
  import Icon from './Icon.svelte';
  import RoleTag from './RoleTag.svelte';

  interface Props {
    ports: Port[];
    onSelect?: (port: Port) => void;
    /** Model and "rear panel", shown above the ports with the LED legend. */
    caption?: string;
    size?: 'md' | 'sm';
    label?: string;
    class?: string;
  }

  let { ports, onSelect, caption, size = 'md', label, class: cls }: Props = $props();

  function describe(p: Port): string {
    const up = p.link !== 'down';
    const params = {
      label: p.label,
      role: p.roleLabel ?? t(`role.${p.role ?? 'off'}`),
      state: up ? (p.speed ?? t('ports.linkUp')) : t('ports.noLink'),
    };
    return [t(p.here ? 'ports.a11yHere' : 'ports.a11y', params), ...(p.marks ?? []).map((m) => m.label)].join(
      ', ',
    );
  }

  /* A switch (#401) */
  const BLOCK = 12;
  const dense = $derived(ports.length > DENSE);
  const blocks = $derived(
    Array.from({ length: Math.ceil(ports.length / BLOCK) }, (_, i) =>
      ports.slice(i * BLOCK, (i + 1) * BLOCK),
    ),
  );
  const used = $derived(
    (Object.keys(ROLE_ICON) as Role[]).filter((r) => ports.some((p) => (p.role ?? 'off') === r)),
  );
  const marks = $derived([
    ...new Map(ports.flatMap((p) => p.marks ?? []).map((m) => [m.icon + m.label, m])).values(),
  ]);
  const tip = (p: Port) => [describe(p), p.note].filter(Boolean).join(', ');

  function onkeydown(e: KeyboardEvent) {
    const buttons = [...(e.currentTarget as HTMLElement).querySelectorAll<HTMLButtonElement>('button')];
    const i = buttons.indexOf(document.activeElement as HTMLButtonElement);
    if (i < 0) return;
    const next = {
      ArrowRight: i + (dense ? 2 : 1),
      ArrowLeft: i - (dense ? 2 : 1),
      Home: 0,
      End: buttons.length - 1,
      ...(dense ? { ArrowDown: i + 1, ArrowUp: i - 1 } : {}),
    }[e.key];
    if (next === undefined) return;
    e.preventDefault();
    buttons[Math.max(0, Math.min(buttons.length - 1, next))]?.focus();
  }
</script>

<div class={['ports', size, dense && 'dense', cls]}>
  {#if caption}
    <div class="caption">
      <span>{caption}</span>
      <span class="legend"><span class="led on"></span>{t('ports.linkUp')}</span>
      <span class="legend"><span class="led"></span>{t('ports.noLink')}</span>
    </div>
  {/if}
  {#if dense}
    <!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
    <div class="blocks" role="group" aria-label={label ?? t('ports.label')} {onkeydown}>
      {#each blocks as block (block[0]!.label)}
        <ul
          class="block"
          aria-label={t('ports.range', { from: block[0]!.label, to: block[block.length - 1]!.label })}
        >
          {#each block as p (p.label)}
            {const up = $derived(p.link !== 'down')}
            {const role = $derived(p.role ?? 'off')}
            <li>
              {#snippet cell()}
                <span class="sr-only">{tip(p)}</span>
                <span class="top" aria-hidden="true">
                  <span class={['no', p.here && 'me']}>{p.label}</span>
                  {#each p.marks ?? [] as m (m.icon)}<Icon name={m.icon} size={11} />{/each}
                </span>
                <span class={['jack', role]} aria-hidden="true">
                  <Icon name={ROLE_ICON[role]} size={15} />
                </span>
                <span class="speed" aria-hidden="true">
                  <span class={['led', up && p.activity === false && 'idle']}></span>{up
                    ? (p.short ?? '')
                    : ''}
                </span>
              {/snippet}
              {#if onSelect}
                <button
                  type="button"
                  class={['cell', up && 'up', p.selected && 'selected']}
                  aria-pressed={!!p.selected}
                  title={tip(p)}
                  onclick={() => onSelect(p)}
                >
                  {@render cell()}
                </button>
              {:else}
                <div class={['cell', up && 'up', p.selected && 'selected']} title={tip(p)}>
                  {@render cell()}
                </div>
              {/if}
            </li>
          {/each}
        </ul>
      {/each}
    </div>
    <p class="keys" aria-hidden="true">
      {#each used as r (r)}
        <span class="legend">
          <span class={['key', r]}><Icon name={ROLE_ICON[r]} size={11} /></span>{t(`role.${r}`)}
        </span>
      {/each}
      {#each marks as m (m.icon + m.label)}
        <span class="legend"><Icon name={m.icon} size={13} />{m.label}</span>
      {/each}
      {#if ports.some((p) => p.here)}
        <span class="legend">
          <span class="no me">{ports.find((p) => p.here)!.label}</span>{t('ports.here')}
        </span>
      {/if}
    </p>
  {:else}
    <!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
    <ul class="row" aria-label={label ?? t('ports.label')} {onkeydown}>
      {#each ports as p (p.label)}
        {const up = $derived(p.link !== 'down')}
        {const role = $derived(p.role ?? 'off')}
        <li>
          {#snippet body()}
            <span class="sr-only">{describe(p)}{p.note ? `, ${p.note}` : ''}</span>
            <span class="num" aria-hidden="true">
              {size === 'sm' ? p.label : t('ports.port', { label: p.label })}
            </span>
            <span class={['socket', role]} aria-hidden="true">
              <span class="led"></span>
              <span class={['led', up && p.activity === false && 'idle']}></span>
            </span>
            <span aria-hidden="true"><RoleTag {role}>{p.roleLabel}</RoleTag></span>
            {#if size !== 'sm'}
              <span class="speed" aria-hidden="true">{up ? (p.speed ?? '') : t('ports.noLink')}</span>
            {:else if up && p.speed}
              <span class="speed" aria-hidden="true">{p.speed}</span>
            {/if}
            {#if p.note}<span class="note" aria-hidden="true" title={p.note}>{p.note}</span>{/if}
            {#each p.marks ?? [] as m (m.icon + m.label)}
              <span class="mark" aria-hidden="true"><Icon name={m.icon} size={13} />{m.label}</span>
            {/each}
            {#if p.here}<span class="here" aria-hidden="true">{t('ports.here')}</span>{/if}
          {/snippet}
          {#if onSelect}
            <button
              type="button"
              class={['port', up && 'up', p.selected && 'selected']}
              aria-pressed={!!p.selected}
              onclick={() => onSelect(p)}
            >
              {@render body()}
            </button>
          {:else}
            <div class={['port', up && 'up', p.selected && 'selected']}>{@render body()}</div>
          {/if}
        </li>
      {/each}
    </ul>
  {/if}
</div>

<style>
  .ports {
    display: flex;
    flex-direction: column;
    gap: 10px;
    padding: 14px 16px;
    background: var(--chassis);
    border-radius: var(--radius-lg);
    color: var(--chassis-ink);
  }
  .caption {
    display: flex;
    flex-wrap: wrap;
    gap: 6px 14px;
    font-size: 12px;
    line-height: 16px;
  }
  .caption > span:first-child {
    margin-right: auto;
  }
  .legend {
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }
  .row {
    display: flex;
    gap: 10px;
    margin: 0;
    padding: 0;
    list-style: none;
    overflow-x: auto;
  }
  li {
    flex: 1;
    min-width: 0;
    display: flex;
  }
  .port {
    flex: 1;
    min-width: 64px;
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 6px;
    padding: 10px 4px;
    border-radius: 12px;
    border: 2px solid transparent;
    background: transparent;
    font: inherit;
    color: inherit;
  }
  button.port {
    cursor: pointer;
  }
  button.port:hover {
    background: rgb(255 255 255 / 0.05);
  }
  /* The chassis is dark in both themes, so selection and focus use chassis-ink (3:1 or better on chassis). */
  .port:focus-visible {
    outline-color: var(--chassis-ink);
  }
  .selected,
  button.selected:hover {
    border-color: var(--chassis-ink);
    background: rgb(255 255 255 / 0.08);
  }
  .num {
    font-size: 11px;
    line-height: 14px;
  }
  .socket {
    width: 52px;
    height: 40px;
    border-radius: 6px;
    background: var(--socket);
    border: 3px solid var(--role-off);
    display: flex;
    justify-content: space-between;
    padding: 4px;
  }
  .led {
    width: 7px;
    height: 7px;
    border-radius: 99px;
    background: var(--led-off);
  }
  .led.on,
  .up .led {
    background: var(--led-up);
  }
  .up .led.idle {
    background: var(--led-off);
  }
  .speed {
    font-size: 11px;
    line-height: 14px;
    font-variant-numeric: tabular-nums;
    white-space: nowrap;
  }
  .note {
    max-width: 100%;
    font-size: 11px;
    line-height: 14px;
    text-align: center;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    opacity: 0.8;
  }
  .here {
    font-size: 11px;
    line-height: 16px;
    font-weight: 700;
    white-space: nowrap;
    color: var(--on-accent);
    background: var(--accent-hover);
    padding: 1px 8px;
    border-radius: var(--radius-pill);
  }
  .mark {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    font-size: 11px;
    line-height: 14px;
    white-space: nowrap;
  }

  /* A switch (#401): blocks of twelve ports, odd on top. */
  .blocks {
    display: flex;
    flex-wrap: wrap;
    gap: 12px 16px;
  }
  .block {
    display: grid;
    grid-template: repeat(2, auto) / repeat(6, minmax(0, 1fr));
    grid-auto-flow: column;
    gap: 2px;
    flex: 0 1 284px;
    margin: 0;
    padding: 0;
    list-style: none;
  }
  .cell {
    flex: 1;
    min-width: 0;
    min-height: 44px;
    box-sizing: border-box;
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 3px;
    padding: 4px 1px;
    border: 2px solid transparent;
    border-radius: var(--radius-sm);
    background: transparent;
    font: inherit;
    color: inherit;
  }
  button.cell {
    cursor: pointer;
  }
  button.cell:hover {
    background: rgb(255 255 255 / 0.05);
  }
  .cell:focus-visible {
    outline-color: var(--chassis-ink);
  }
  .top {
    display: inline-flex;
    align-items: center;
    gap: 3px;
    height: 14px;
  }
  .no {
    font-size: 11px;
    line-height: 14px;
    font-variant-numeric: tabular-nums;
  }
  .me {
    font-weight: 700;
    color: var(--on-accent);
    background: var(--accent-hover);
    padding: 0 5px;
    border-radius: var(--radius-pill);
  }
  .jack {
    width: 34px;
    height: 24px;
    box-sizing: border-box;
    display: flex;
    align-items: center;
    justify-content: center;
    border: 2px solid var(--role-off);
    border-radius: 5px;
    background: var(--socket);
  }
  .dense .speed {
    display: inline-flex;
    align-items: center;
    gap: 3px;
    height: 12px;
    font-size: 10px;
    line-height: 12px;
  }
  .dense .cell .led {
    width: 6px;
    height: 6px;
  }
  @media (max-width: 639.98px) {
    .dense {
      padding: 12px 6px;
    }
    .block {
      flex: 1 1 264px;
    }
  }
  .keys {
    display: flex;
    flex-wrap: wrap;
    gap: 6px 14px;
    margin: 0;
    font-size: 12px;
    line-height: 16px;
  }
  .key {
    display: inline-flex;
    padding: 2px 4px;
    border: 2px solid var(--role-off);
    border-radius: 4px;
    background: var(--socket);
  }
  .trunk,
  .wan {
    border-color: var(--role-wan);
  }
  .wan2 {
    border-color: var(--role-wan2);
  }
  .lan {
    border-color: var(--role-lan);
  }
  .guest {
    border-color: var(--role-guest);
  }
  .iot {
    border-color: var(--role-iot);
  }
  .tv {
    border-color: var(--role-tv);
  }
  .off {
    border-color: var(--role-off);
  }
  .sm .socket {
    width: 34px;
    height: 26px;
    border-width: 2px;
    padding: 3px;
  }
  .sm .led {
    width: 5px;
    height: 5px;
  }
  .sm .port {
    min-width: 44px;
    padding: 4px 2px;
    gap: 4px;
  }
  .sm .row {
    gap: 4px;
  }
  @media (pointer: coarse) {
    .port {
      min-height: var(--touch-target);
    }
  }
</style>
