<!--
  @component
  The ApplyFlow board (#13) as static states: pending, applying, confirming, a failed check, another session,
  lost connection, reverted and rolled back. Rendered once per theme by Gallery. The live flow runs in the app
  ("Try safe apply" in the demo strip).
-->
<script lang="ts">
  import type { HealthCheck, PendingChange } from '$api';
  import Card from '$lib/components/Card.svelte';
  import ApplyBanner from '$lib/apply/ApplyBanner.svelte';
  import ApplyStatusPill from '$lib/apply/ApplyStatusPill.svelte';
  import OutcomeBanner from '$lib/apply/OutcomeBanner.svelte';
  import PendingBanner from '$lib/apply/PendingBanner.svelte';

  let { theme }: { theme: string } = $props();

  const changes: PendingChange[] = [
    {
      config: 'wireless',
      op: 'set',
      section: 'radio1',
      option: 'channel',
      value: '44',
      label: 'Wi-Fi channel 36 → 44',
    },
    {
      config: 'wireless',
      op: 'set',
      section: 'guest_2g',
      option: 'disabled',
      value: '0',
      label: 'Guest network on',
    },
  ];
  const ok: HealthCheck[] = ['wan', 'lan', 'ui', 'dns'].map((id) => ({ id, status: 'ok' }) as HealthCheck);
  const checking: HealthCheck[] = [
    { id: 'wan', status: 'ok' },
    { id: 'lan', status: 'ok' },
    { id: 'ui', status: 'pending' },
    { id: 'dns', status: 'skipped', detail: 'down-before' },
  ];
  const failed: HealthCheck[] = [
    { id: 'wan', status: 'ok' },
    { id: 'lan', status: 'ok' },
    { id: 'ui', status: 'fail', detail: 'not-listening' },
    { id: 'dns', status: 'ok' },
  ];
  const at = Math.floor(new Date(2026, 10, 22, 14, 7).getTime() / 1000);
</script>

<div class="grid" aria-label="Safe apply, {theme}" role="group">
  <h2 class="text-title">Safe apply</h2>

  <Card title="Status pill" meta="Top bar">
    <div class="row">
      <ApplyStatusPill state="staged" pending={2} />
      <ApplyStatusPill state="applying" />
      <ApplyStatusPill state="confirming" secondsLeft={47} />
      <ApplyStatusPill state="rolling-back" />
    </div>
  </Card>

  <Card title="1 · Pending" meta="Flat banner">
    <PendingBanner count={2} {changes} />
  </Card>

  <Card title="2 · Applying" meta="ApplyBanner">
    <ApplyBanner phase="applying" secondsLeft={60} />
  </Card>

  <Card title="3 · Confirm" meta="Checks running, DNS was down before">
    <div class="stack">
      <ApplyBanner phase="confirming" secondsLeft={52} checks={checking} />
      <ApplyBanner phase="confirming" secondsLeft={47} checks={ok} />
    </div>
  </Card>

  <Card title="3 · A check failed" meta="Rolling back">
    <ApplyBanner phase="rolling-back" secondsLeft={12} checks={failed} />
  </Card>

  <Card title="Another session" meta="Conflict">
    <ApplyBanner phase="confirming" secondsLeft={38} checks={ok} foreign />
  </Card>

  <Card title="Lost connection" meta="The router reverts by itself">
    <div class="stack">
      <ApplyBanner phase="confirming" secondsLeft={21} checks={ok} lost />
      <ApplyBanner phase="confirming" secondsLeft={0} checks={ok} lost />
    </div>
  </Card>

  <Card title="4 · Rolled back" meta="Try again or Discard">
    <div class="stack">
      <OutcomeBanner last={{ outcome: 'rolled-back', reason: 'timeout', at, changes: 2 }} restored />
      <OutcomeBanner last={{ outcome: 'rolled-back', reason: 'check:ui', at, changes: 2 }} restored />
      <OutcomeBanner last={{ outcome: 'reverted', at, changes: 2 }} restored />
      <OutcomeBanner last={{ outcome: 'failed', reason: 'lost', at, changes: 2 }} restored={false} />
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
  .stack {
    display: flex;
    flex-direction: column;
    gap: var(--space-3);
  }
</style>
