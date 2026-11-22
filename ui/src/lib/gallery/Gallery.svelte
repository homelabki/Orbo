<!--
  @component
  Component gallery (dev and demo builds only, open with ?gallery). Shows every base component in the light
  and dark themes side by side; the theme switch sets the page theme used by overlays (Modal, toasts).
  Sample content here is fixture data, not product copy, so it is not in en.json.
-->
<script lang="ts">
  import { t } from '$i18n';
  import { ICONS, type IconName } from '$lib/icons';
  import { getThemePreference, setThemePreference, type ThemePreference } from '$lib/theme';
  import { toast } from '$lib/toast.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Logo from '$lib/components/Logo.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import ToastRegion from '$lib/components/ToastRegion.svelte';
  import LostConnection from '$lib/states/LostConnection.svelte';
  import Showcase from './Showcase.svelte';
  import StatesShowcase from './StatesShowcase.svelte';
  import ApplyShowcase from './ApplyShowcase.svelte';
  import { galleryConnection } from './states-demo.svelte';

  let pref: ThemePreference = $state(getThemePreference());
  let modal: false | 'confirm' | 'danger' = $state(false);
  let rebooting = $state(false);

  const themeOptions = (['system', 'light', 'dark'] as const).map((v) => ({
    value: v,
    label: t(`theme.${v}`),
  }));
  const icons = Object.keys(ICONS) as IconName[];

  function reboot() {
    rebooting = true;
    setTimeout(() => {
      rebooting = false;
      modal = false;
      toast({ title: 'Rebooting', body: 'Orbo Home is back in about a minute.', tone: 'info' });
    }, 800);
  }
</script>

<div class="page">
  <header class="top">
    <Logo size={28} withName />
    <span class="text-label text-ink-muted">Component gallery</span>
    <Select
      class="theme"
      label="Page theme"
      options={themeOptions}
      bind:value={pref}
      onchange={() => setThemePreference(pref)}
    />
  </header>
  <LostConnection class="lost" connection={galleryConnection} applyNote />

  <div class="panes">
    {#each ['light', 'dark'] as theme (theme)}
      <section class="pane" data-theme={theme} aria-label="{theme} theme">
        <Showcase {theme} />
        <StatesShowcase {theme} />
        <ApplyShowcase {theme} />
      </section>
    {/each}
  </div>

  <section class="pane overlays" aria-label="Overlays and icons">
    <h2 class="text-heading">Overlays</h2>
    <div class="row">
      <Button onclick={() => (modal = 'confirm')} icon="power">Reboot router…</Button>
      <Button variant="danger-quiet" onclick={() => (modal = 'danger')}>Factory reset…</Button>
      <Button
        variant="ghost"
        onclick={() => toast({ title: 'Saved', body: 'Living room TV renamed.', tone: 'success' })}
      >
        Show a toast
      </Button>
      <Badge tone="info">Esc closes</Badge>
    </div>

    <h2 class="text-heading">Icons ({icons.length})</h2>
    <ul class="icons">
      {#each icons as name (name)}
        <li>
          <Icon {name} size={20} />
          <span class="text-caption text-ink-muted">{name}</span>
        </li>
      {/each}
    </ul>
  </section>
</div>

<Modal
  open={modal === 'confirm'}
  onClose={() => (modal = false)}
  busy={rebooting}
  title="Reboot the router?"
  description="Everyone on Orbo Home loses internet for about a minute."
  icon="power"
>
  {#snippet footer()}
    <Button onclick={() => (modal = false)} disabled={rebooting}>Cancel</Button>
    <Button variant="primary" onclick={reboot} disabled={rebooting}>
      {rebooting ? t('common.loading') : 'Reboot now'}
    </Button>
  {/snippet}
</Modal>

<Modal
  open={modal === 'danger'}
  onClose={() => (modal = false)}
  tone="danger"
  icon="alert"
  title="Reset Orbo Home to factory settings?"
  description="All networks, passwords, port roles and rules are erased. Devices disconnect until you run setup again."
>
  {#snippet footer()}
    <Button onclick={() => (modal = false)}>Keep my settings</Button>
    <Button variant="danger" onclick={() => (modal = false)}>Erase and reset</Button>
  {/snippet}
</Modal>

<ToastRegion />

<style>
  .page {
    min-height: 100dvh;
    background: var(--bg);
    color: var(--ink);
  }
  .top {
    display: flex;
    flex-wrap: wrap;
    align-items: end;
    gap: var(--space-4);
    padding: var(--space-4) var(--space-6);
    background: var(--surface);
    border-bottom: 1px solid var(--border);
  }
  .top :global(.theme) {
    margin-left: auto;
    min-width: 160px;
  }
  .page :global(.lost) {
    position: sticky;
    top: 0;
    z-index: 10;
  }
  .panes {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 560px), 1fr));
  }
  .pane {
    min-width: 0;
    padding: var(--space-6);
    background: var(--bg);
    color: var(--ink);
  }
  .overlays {
    display: flex;
    flex-direction: column;
    gap: var(--space-4);
    border-top: 1px solid var(--border);
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: var(--space-2);
  }
  .icons {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(104px, 1fr));
    gap: var(--space-2);
    margin: 0;
    padding: 0;
    list-style: none;
  }
  .icons li {
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 4px;
    padding: var(--space-3) var(--space-1);
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  @media (max-width: 639px) {
    .top,
    .pane {
      padding: var(--space-4);
    }
  }
</style>
