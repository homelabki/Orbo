<!--
  @component
  "Why isn't it working?" (#357): one button that tests the line in use from the cable to a web page, the steps
  as they come, then one sentence that says where it breaks and what to do. Ping, traceroute and DNS lookup of
  a chosen host are folded below. Nothing runs before the button is pressed. `auto`: pressed
  elsewhere already; `onauto` runs once it started.
-->
<script lang="ts">
  import { onDestroy, onMount, untrack } from 'svelte';
  import { backend, type CheckStatus, type CheckStepId, type CheckTool, type Result } from '$api';
  import { t } from '$i18n';
  import { clockTime } from '$lib/apply/format';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { href } from '$lib/router.svelte';
  import { describeError } from '$lib/states/describe';
  import { checkFix, checkTone } from './check';

  let { auto = false, onauto }: { auto?: boolean; onauto?: () => void } = $props();

  const STEPS: CheckStepId[] = ['link', 'address', 'gateway', 'internet', 'dns', 'web'];
  const TOOLS: CheckTool[] = ['ping', 'trace', 'dns'];

  let s = $state.raw<CheckStatus | null>(null);
  let failure = $state<string | null>(null);
  let busy = $state(false);
  let tool = $state<CheckTool>('ping');
  let host = $state('');
  let hostError = $state<string | undefined>();
  let timer: ReturnType<typeof setTimeout> | undefined;
  let gone = false;

  const going = $derived(!!s?.running || !!s?.tool?.running);
  const line = $derived(
    s?.line?.name ?? (s?.line?.interface === 'satellite' ? t('internet.check.mainLine') : undefined),
  );
  const fix = $derived(s?.verdict ? checkFix(s.verdict) : undefined);

  function take(r: Result<CheckStatus>) {
    clearTimeout(timer);
    if (gone) return;
    if (r.ok) s = r.data;
    else if (!s) return;
    // A failed poll (the router is busy, the page lost it for a moment) is tried again while something runs.
    if (s?.running || s?.tool?.running)
      timer = setTimeout(async () => take(await backend.check.status()), r.ok ? 700 : 2000);
  }

  async function act(call: () => Promise<Result<CheckStatus>>) {
    failure = null;
    hostError = undefined;
    busy = true;
    const r = await call();
    busy = false;
    if (!r.ok) {
      if (r.error.fields?.host) hostError = t(`internet.check.host.${r.error.fields.host}`);
      else {
        const d = describeError(r.error);
        failure = `${d.reason} ${d.fix}`;
      }
      return;
    }
    take(r);
  }

  const start = () => act(() => backend.check.start());

  $effect(() => {
    // The address changes only once it runs: that may mount this screen again, which then joins the run.
    if (auto) untrack(() => void start().then(() => onauto?.()));
  });
  onMount(async () => {
    if (!auto) take(await backend.check.status());
  });
  onDestroy(() => {
    gone = true;
    clearTimeout(timer);
  });
</script>

<Card title={t('internet.check.title')}>
  <div class="body">
    <p class="muted">{t('internet.check.lead')}</p>
    <div class="row">
      <Button variant="primary" onclick={start} disabled={busy || s?.running}>
        {t(s?.running ? 'internet.check.running' : s?.verdict ? 'internet.check.again' : 'internet.check.go')}
      </Button>
      {#if s?.finished && !s.running}
        <span class="muted small">{t('internet.check.at', { time: clockTime(s.finished) })}</span>
      {/if}
    </div>

    {#if s?.verdict && !s.running}
      <Banner tone={checkTone(s.verdict)} title={t(`internet.check.${s.verdict}.title`)}>
        {t(`internet.check.${s.verdict}.text`, {
          line: line ?? t('internet.check.theLine'),
          down: s.down?.join(', ') ?? '',
          host: s.host ?? '',
        })}
        {#snippet actions()}
          {#if fix}<a href={href(fix)}>{t(`internet.check.${s!.verdict}.fix`)}</a>{/if}
        {/snippet}
      </Banner>
    {/if}

    {#if s && (s.running || s.steps.length)}
      <ol aria-live="polite">
        {#each STEPS as id (id)}
          {const r = $derived(s.steps.find((x) => x.id === id))}
          {#if r || s.running}
            <li class={r?.status ?? 'wait'}>
              <span class="dot" aria-hidden="true"></span>
              <span class="name">{t(`internet.check.step.${id}`)}</span>
              <span class="muted small">
                {[
                  r ? t(`internet.check.result.${r.status}`) : '…',
                  r?.address,
                  r?.ms !== undefined ? `${r.ms} ms` : '',
                ]
                  .filter(Boolean)
                  .join(' · ')}
              </span>
            </li>
          {/if}
        {/each}
      </ol>
    {/if}

    <details>
      <summary>{t('internet.check.tools')}</summary>
      <form
        onsubmit={(e) => {
          e.preventDefault();
          void act(() => backend.check.tool(tool, host.trim()));
        }}
      >
        <Select
          label={t('internet.check.tool')}
          options={TOOLS.map((v) => ({ value: v, label: t(`internet.check.tool.${v}`) }))}
          bind:value={tool}
        />
        <TextField
          label={t('internet.check.host')}
          placeholder="openwrt.org"
          autocomplete="off"
          autocapitalize="none"
          spellcheck="false"
          mono
          error={hostError}
          bind:value={host}
        />
        <div>
          <Button variant="primary" type="submit" disabled={busy || going || !host.trim()}>
            {t(s?.tool?.running ? 'internet.check.running' : 'internet.check.run')}
          </Button>
        </div>
      </form>
      {#if s?.tool}
        <p class="muted small">
          {t(`internet.check.tool.${s.tool.kind}`)} · {s.tool.host} · {clockTime(s.tool.started)}
        </p>
        <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
        <pre tabindex="0" aria-label={t('internet.check.output')}>{s.tool.output || '…'}</pre>
      {/if}
    </details>
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </div>
</Card>

<style>
  .body,
  form {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  form {
    margin: 12px 0;
  }
  p {
    margin: 0;
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 12px;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 12px;
  }
  ol {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  li {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 2px 10px;
    padding: 7px 0;
    border-bottom: 1px solid var(--border);
  }
  .name {
    flex: 1;
    min-width: 150px;
  }
  .dot {
    width: 9px;
    height: 9px;
    border-radius: 99px;
    background: var(--border);
  }
  .ok .dot {
    background: var(--success);
  }
  .warn .dot {
    background: var(--warning);
  }
  .fail .dot {
    background: var(--danger);
  }
  .fail .name {
    font-weight: 600;
  }
  summary {
    cursor: pointer;
    font-weight: 600;
  }
  pre {
    margin: 6px 0 0;
    padding: 10px 12px;
    max-height: 320px;
    overflow: auto;
    font-family: var(--font-mono);
    font-size: 12px;
    line-height: 18px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  @media (pointer: coarse) {
    summary {
      display: flex;
      align-items: center;
      min-height: var(--touch-target);
    }
  }
</style>
