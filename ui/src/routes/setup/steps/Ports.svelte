<!--
  Step 3, Port roles (#24, boards W3-PortRoles and M-Wizard): the shared port roles editor
  (ports/RolesEditor.svelte, also on the LAN screen) on the ports from `ports.list`, kept in the draft and
  checked by `wizard.validate` on Next. Link state and speed follow the cables while the step is open.
  In switch mode (#401, chosen or proposed) the roles are a switch's, and a banner offers the router's.
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte';
  import { backend, type PortInfo, type PortRoles, type WizardIssue, type WizardPlan } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import type { StepProps } from '../steps';
  import RolesEditor from '../ports/RolesEditor.svelte';
  import { portIssues, rolesForMode } from '../ports/roles';
  import { setSection, wizard } from '../draft.svelte';

  interface Section {
    roles: PortRoles;
  }

  let { draft, onChange, onValid, registerNext }: StepProps<Section> = $props();

  const POLL_MS = 5000;
  const uid = $props.id();

  let ports: PortInfo[] | undefined = $state();
  // svelte-ignore state_referenced_locally
  let roles: PortRoles | undefined = $state(draft ? { ...draft.roles } : undefined);
  let suggested: PortRoles = $state({});
  let model = $state('');
  let base: WizardPlan | null = null;
  let failed = $state(false);
  let selected: string | undefined = $state();
  let expanded: string | undefined = $state();
  let issues: WizardIssue[] = $state([]);

  const isSwitch = $derived((wizard.sections.internet as { mode?: string } | undefined)?.mode === 'switch');
  /** No WAN port of its own: any port can be the Internet one. */
  function useAsRouter() {
    setSection('internet', { mode: 'single', uplinks: [{ interface: 'wan', proto: 'dhcp' }] });
    issues = [];
    const first = ports?.find((p) => !p.is_request_port)?.device;
    const now = rolesForMode(roles ?? {}, false);
    roles = first && !Object.values(now).includes('wan') ? { ...now, [first]: 'wan' } : now;
    if (first) selected = first;
  }

  const here = $derived(ports?.find((p) => p.is_request_port));
  const valid = $derived(!!ports && !!roles && !(here && (roles[here.device] ?? here.role) === 'off'));

  function seed(list: PortInfo[], now: PortRoles) {
    const start: PortRoles = {};
    for (const p of list) start[p.device] = roles?.[p.device] ?? now[p.device] ?? p.role;
    roles = rolesForMode(start, isSwitch);
  }

  async function load() {
    failed = false;
    const [lr, rr] = await Promise.all([backend.ports.list(), backend.ports.getRoles()]);
    if (!lr.ok || !rr.ok) {
      failed = true;
      return;
    }
    suggested = rr.data.suggested;
    seed(lr.data, rr.data.roles);
    ports = lr.data;
  }

  onMount(() => {
    void load();
    void backend.wizard.defaults().then((r) => (base = r.ok ? r.data : null));
    void backend.system.board().then((r) => (model = r.ok ? r.data.model : ''));
    const timer = setInterval(() => {
      if (!ports) return;
      void backend.ports.list().then((r) => {
        if (r.ok && r.data.length === ports?.length) ports = r.data;
      });
    }, POLL_MS);
    registerNext(next);
    return () => {
      clearInterval(timer);
      registerNext(null);
    };
  });

  // untrack: saving the draft reads all of it (JSON), which must not make these effects depend on it.
  $effect(() => {
    const r = roles && $state.snapshot(roles);
    if (r && ports) untrack(() => onChange({ roles: r }));
  });
  $effect(() => {
    const ok = valid;
    untrack(() => onValid(ok));
  });

  async function next(): Promise<boolean> {
    if (!roles || !ports) return false;
    const found = await portIssues(base, {
      ports: { roles: $state.snapshot(roles) },
      internet: isSwitch
        ? { mode: 'switch', uplinks: [] }
        : base?.internet?.mode === 'switch'
          ? { mode: 'single', uplinks: [{ interface: 'wan', proto: 'dhcp' }] }
          : base?.internet,
    });
    issues = found;
    if (!found.length) return true;
    const dev = /^ports\.roles\.(.+)$/.exec(found[0]!.field)?.[1];
    if (dev && ports.some((p) => p.device === dev)) {
      selected = dev;
      expanded = dev;
    }
    await tick();
    document.getElementById(`${uid}-issues`)?.focus();
    return false;
  }
</script>

{#if failed}
  <Banner tone="danger" title={t('setup.ports.loadFailed')}>
    {#snippet actions()}
      <Button icon="refresh" onclick={() => void load()}>{t('common.retry')}</Button>
    {/snippet}
  </Banner>
{:else if !ports || !roles}
  <Skeleton lines={5} announce />
{:else}
  {#if isSwitch}
    <Banner tone="info" title={t('setup.ports.switch.title')}>
      {t('setup.ports.switch.body')}
      {#snippet actions()}
        <Button onclick={useAsRouter}>{t('setup.ports.switch.router')}</Button>
      {/snippet}
    </Banner>
  {/if}
  <RolesEditor
    {ports}
    bind:roles
    suggested={isSwitch ? Object.fromEntries(ports.map((p) => [p.device, 'lan' as const])) : suggested}
    {isSwitch}
    {model}
    bind:issues
    issuesId="{uid}-issues"
    bind:selected
    bind:expanded
  />
{/if}
