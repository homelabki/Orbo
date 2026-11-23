<!--
  @component
  The States board (#20): empty, loading, error, lost connection and missing package, wired to the gallery's
  own mock router so every state can be triggered. Rendered once per theme by Gallery.
-->
<script lang="ts">
  import type { ApiError, Result } from '$api';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import FeatureGate from '$lib/states/FeatureGate.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { galleryConnection, galleryFeatures, simulate } from './states-demo.svelte';

  let { theme }: { theme: string } = $props();

  const timeout: ApiError = {
    kind: 'timeout',
    call: 'iwinfo.info',
    code: 7,
    message: 'Request timed out',
  };
  const fixedAt = new Date(2026, 10, 22, 14, 2, 18);
  let retrying = $state(false);
  function retry() {
    retrying = true;
    setTimeout(() => (retrying = false), 900);
  }

  // A live resource: loads for a second, then shows data or an error depending on the switch below.
  let nextFails = $state(false);
  const wifi = resource<{ networks: number; online: number }>(
    () =>
      new Promise<Result<{ networks: number; online: number }>>((done) =>
        setTimeout(
          () =>
            done(
              nextFails
                ? {
                    ok: false,
                    error: { kind: 'unknown', call: 'network.wireless.status', message: 'ubus: status 9' },
                  }
                : { ok: true, data: { networks: 3, online: 19 } },
            ),
          1000,
        ),
      ),
    { connection: null },
  );
</script>

<div class="grid" aria-label="States, {theme}" role="group">
  <h2 class="text-title">States</h2>

  <Card title="Empty state" meta="Firewall › Port forwards">
    <EmptyState
      icon="firewall"
      title="No port forwards yet"
      body="Add one to reach a game server, camera or NAS from outside your home."
    >
      {#snippet action()}<Button variant="primary" icon="plus">Add port forward</Button>{/snippet}
    </EmptyState>
  </Card>

  <Card title="Missing package" meta="Traffic › Per device">
    <FeatureGate feature="nlbwmon" store={galleryFeatures}>
      <Banner tone="success" title="Traffic per device is on.">nlbwmon counts what each device uses.</Banner>
    </FeatureGate>
    <div class="row">
      <Button
        size="sm"
        onclick={() => (simulate.failNextInstall = !simulate.failNextInstall)}
        aria-pressed={simulate.failNextInstall}
      >
        {simulate.failNextInstall ? 'Next install fails' : 'Make the next install fail'}
      </Button>
      <Button size="sm" variant="ghost" icon="refresh" onclick={() => simulate.reset()}>
        Uninstall again
      </Button>
    </div>
  </Card>

  <Card title="Installed feature" meta="Internet › Dual WAN">
    <FeatureGate feature="mwan3" store={galleryFeatures}>
      <Banner tone="success" title="Backup internet is ready.">Cable takes over if Fiber goes down.</Banner>
    </FeatureGate>
  </Card>

  <Card title="Error state" meta="Wi-Fi status">
    <ErrorBanner error={timeout} what="the Wi-Fi status" onRetry={retry} {retrying} at={fixedAt} reassure />
  </Card>

  <Card title="Loading, then data or error" meta="resource()">
    {#if wifi.status === 'loading'}
      <LoadingSkeleton shape="stats" count={2} what="Wi-Fi" />
    {:else if wifi.status === 'error' && wifi.error}
      <ErrorBanner
        error={wifi.error}
        what="the Wi-Fi status"
        onRetry={wifi.reload}
        retrying={wifi.refreshing}
        at={wifi.failedAt}
      />
    {:else if wifi.data}
      <p class="data">{wifi.data.networks} Wi-Fi networks · {wifi.data.online} devices on Wi-Fi</p>
    {/if}
    <div class="row">
      <Button size="sm" icon="refresh" onclick={wifi.reload} disabled={wifi.refreshing}>Reload</Button>
      <Button size="sm" onclick={() => (nextFails = !nextFails)} aria-pressed={nextFails}>
        {nextFails ? 'Loads fail' : 'Make loads fail'}
      </Button>
    </div>
  </Card>

  <Card title="Loading" meta="Clients table">
    <LoadingSkeleton shape="table" what="devices" />
  </Card>
  <Card title="Loading" meta="Dashboard card · list · stat row">
    <LoadingSkeleton shape="card" what="internet status" />
    <LoadingSkeleton shape="list" count={3} what="networks" />
    <LoadingSkeleton shape="stats" what="usage" />
  </Card>
  <Card title="Loading" meta="Card grid">
    <LoadingSkeleton shape="grid" count={2} what="Wi-Fi networks" />
  </Card>

  <Card title="Lost connection" meta="Every screen, under the top bar">
    <p class="muted">The banner shows at the top of this page. The countdown probes the router.</p>
    <div class="row">
      <Button size="sm" onclick={() => simulate.unplug()} disabled={galleryConnection.lost}>
        Lose connection
      </Button>
      <Button size="sm" onclick={() => simulate.plugIn()} disabled={!simulate.routerDown}>
        Bring the router back
      </Button>
    </div>
  </Card>
</div>

<style>
  .grid {
    display: flex;
    flex-direction: column;
    gap: var(--space-4);
    margin-top: var(--space-6);
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: var(--space-2);
  }
  .data {
    margin: 0;
    font-weight: 600;
  }
  .muted {
    margin: 0;
    color: var(--ink-muted);
  }
</style>
