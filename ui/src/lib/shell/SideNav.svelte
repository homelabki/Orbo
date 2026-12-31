<!--
  @component
  Brand, the six navigation groups and the footer ("Open LuCI", collapse toggle). Rendered as the desktop
  sidebar and inside the phone drawer. `collapsed` shows icons only; labels stay as the accessible names.
-->
<script lang="ts">
  import type { Snippet } from 'svelte';
  import { t } from '$i18n';
  import { loadLuci, luci } from '$lib/luci-status.svelte';
  import { href } from '$lib/router.svelte';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Logo from '$lib/components/Logo.svelte';
  import { switchMode } from '$lib/switch-mode.svelte';
  import { VERSION } from '$lib/version';
  import { NAV } from '../../routes/nav';

  interface Props {
    /** Id of the current nav item. */
    current?: string;
    device?: string;
    collapsed?: boolean;
    /** Shows the collapse/expand button (desktop sidebar only). */
    onToggle?: () => void;
    /** Called after a nav link is followed (the drawer closes). */
    onNavigate?: () => void;
    /** Extra footer content (the account panel in the drawer). */
    footer?: Snippet;
    id?: string;
    /** 44 px rows everywhere (the phone drawer). */
    large?: boolean;
  }

  let {
    current,
    device,
    collapsed = false,
    onToggle,
    onNavigate,
    footer,
    id = 'side',
    large = false,
  }: Props = $props();
  // luci links (#222): the link only shows when LuCI is installed.
  loadLuci();
</script>

<nav class={['side', collapsed && 'collapsed', large && 'large']} aria-label={t('shell.nav')} {id}>
  <div class="brand">
    <Logo size={24} withName={!collapsed} />
    {#if device && !collapsed}<span class="device">{device}</span>{/if}
  </div>
  <div class="groups">
    {#each NAV.filter((g) => g.items.some((i) => !switchMode.hides(i.id))) as group (group.id)}
      <div
        class="group"
        role="group"
        aria-labelledby={collapsed ? undefined : `nav-${id}-${group.id}`}
        aria-label={collapsed ? t(group.label) : undefined}
      >
        {#if !collapsed}<span class="label" id="nav-{id}-{group.id}">{t(group.label)}</span>{/if}
        {#each group.items.filter((i) => !switchMode.hides(i.id)) as item (item.id)}
          {const on = $derived(item.id === current)}
          <a
            class={['item', on && 'active']}
            href={href('/' + item.id)}
            aria-current={on ? 'page' : undefined}
            title={collapsed ? t(item.label) : undefined}
            onclick={() => onNavigate?.()}
          >
            <Icon name={item.icon} size={18} />
            <span class={collapsed ? 'sr-only' : 'text'}>{t(item.label)}</span>
          </a>
        {/each}
      </div>
    {/each}
  </div>
  {#if footer}<div class="extra">{@render footer()}</div>{/if}
  <div class="foot">
    {#if luci.installed}<a
        class="luci"
        href={luci.url}
        target="_blank"
        rel="noopener noreferrer"
        title={collapsed ? t('shell.openLuci') : undefined}
      >
        {#if collapsed}<Icon name="external" size={18} /><span class="sr-only">{t('shell.openLuci')}</span>
        {:else}{t('shell.openLuci')}<Icon name="external" size={13} />{/if}
        <span class="sr-only">{t('shell.newTab')}</span>
      </a>{/if}
    {#if !collapsed}<a
        class="version"
        href={href('/settings')}
        title={t('shell.versionAbout')}
        onclick={() => onNavigate?.()}
      >
        {t('shell.version', { version: VERSION })}
      </a>{/if}
    {#if onToggle}
      <Button
        size="sm"
        iconOnly
        icon={collapsed ? 'chevron-right' : 'chevron-left'}
        class="toggle"
        aria-expanded={!collapsed}
        onclick={onToggle}
      >
        {collapsed ? t('shell.expand') : t('shell.collapse')}
      </Button>
    {/if}
  </div>
</nav>

<style>
  .side {
    display: flex;
    flex-direction: column;
    height: 100%;
    background: var(--surface);
  }
  .brand {
    height: var(--topbar-height);
    flex-shrink: 0;
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 0 18px;
    border-bottom: 1px solid var(--border);
  }
  .collapsed .brand {
    padding: 0;
    justify-content: center;
  }
  .device {
    margin-left: auto;
    font-size: 12px;
    color: var(--ink-muted);
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .groups {
    flex: 1;
    display: flex;
    flex-direction: column;
    gap: 14px;
    padding: 14px 10px;
    overflow-y: auto;
  }
  .group {
    display: flex;
    flex-direction: column;
    gap: 1px;
  }
  .label {
    padding: 0 10px 4px;
    font-size: 11px;
    font-weight: 600;
    letter-spacing: 0.06em;
    text-transform: uppercase;
    color: var(--ink-muted);
  }
  .item {
    display: flex;
    align-items: center;
    gap: 10px;
    min-height: 34px;
    padding: 0 10px;
    border-radius: var(--radius-md);
    color: var(--ink);
    text-decoration: none;
    font-size: 14px;
    font-weight: 500;
  }
  .collapsed .item {
    justify-content: center;
    padding: 0;
    min-height: 40px;
  }
  .item:hover {
    background: var(--surface-sunken);
  }
  .item.active {
    background: var(--accent-tint);
    color: var(--accent-ink);
    font-weight: 600;
  }
  .text {
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .extra {
    border-top: 1px solid var(--border);
    padding: 12px 10px;
  }
  .foot {
    flex-shrink: 0;
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 12px 18px;
    border-top: 1px solid var(--border);
  }
  .collapsed .foot {
    flex-direction: column;
    padding: 12px 0;
  }
  .luci {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    min-height: 32px;
    color: var(--accent);
    font-size: 13px;
    font-weight: 500;
    text-decoration: none;
  }
  .luci:hover {
    color: var(--accent-hover);
    text-decoration: underline;
  }
  .version {
    display: inline-flex;
    align-items: center;
    min-height: 32px;
    color: var(--ink-muted);
    font-size: 12px;
    text-decoration: none;
    white-space: nowrap;
  }
  .version:hover {
    color: var(--ink);
    text-decoration: underline;
  }
  .foot :global(.toggle) {
    margin-left: auto;
  }
  .collapsed .foot :global(.toggle) {
    margin-left: 0;
  }
  /* Drawer: one scrolling column, so the account panel and LuCI link follow the nav. */
  .large {
    overflow-y: auto;
  }
  .large .groups {
    flex: none;
    overflow: visible;
  }
  .large .item,
  .large .luci,
  .large .version {
    min-height: var(--touch-target);
  }
  @media (pointer: coarse) {
    .item,
    .luci,
    .version {
      min-height: var(--touch-target);
    }
  }
</style>
