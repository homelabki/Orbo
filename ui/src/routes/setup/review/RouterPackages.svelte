<!--
  @component
  Router packages (#403) on the review step: what a router installs once the setup is applied and there is
  Internet, the flash it takes, and a switch to leave out what no answer needs. Hidden for an access point, a
  satellite, bridge mode or a switch, and when everything is installed already.
-->
<script lang="ts">
  import { onMount } from 'svelte';
  import { backend, type WizardPlan } from '$api';
  import { t } from '$i18n';
  import Card from '$lib/components/Card.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { formatSize } from '$lib/states/describe';
  import { features } from '$lib/states/features.svelte';
  import { checkInstallSpace, type SpaceCheck } from '$lib/states/install-space';
  import { routerFeatures } from './plan';

  interface Props {
    plan: WizardPlan;
    onchange: (all: boolean) => void;
  }

  let { plan, onchange }: Props = $props();

  const missing = $derived(
    routerFeatures(plan).filter((id) => features.get(id) && !features.get(id)!.installed),
  );
  const offered = $derived(
    routerFeatures({ ...plan, router_packages: true }).filter(
      (id) => features.get(id) && !features.get(id)!.installed,
    ),
  );
  const packages = $derived(missing.flatMap((id) => features.get(id)!.packages));
  let space = $state.raw<SpaceCheck | null>(null);
  const need = $derived(space?.estimate?.needed);
  const free = $derived(space?.estimate?.free);

  onMount(() => void features.ensure());

  $effect(() => {
    const names = [...packages];
    let current = true;
    space = null;
    // Needs the package lists: without Internet there is no figure yet.
    if (names.length)
      void checkInstallSpace(backend, { packages: names }).then((s) => {
        if (current) space = s;
      });
    return () => (current = false);
  });
</script>

{#if offered.length}
  <Card title={t('setup.review.packages.title')}>
    <Toggle
      label={t('setup.review.packages.toggle')}
      description={t('setup.review.packages.about')}
      checked={plan.router_packages !== false}
      onchange={(e) => onchange(e.currentTarget.checked)}
    />
    {#if missing.length}
      <ul>
        {#each missing as id (id)}
          <li>
            <strong>{t(`feature.${id}.name`)}</strong> <span>{features.get(id)!.packages.join(', ')}</span>
          </li>
        {/each}
      </ul>
      <p class={[space?.level === 'block' && 'bad']}>
        {#if space?.level === 'block' && need !== undefined && free !== undefined}
          {t('setup.review.packages.noSpace', { size: formatSize(need), free: formatSize(free) })}
        {:else if need !== undefined && free !== undefined}
          {t('setup.review.packages.size', { size: formatSize(need), free: formatSize(free) })}
        {/if}
        {t('setup.review.packages.when')}
      </p>
    {/if}
  </Card>
{/if}

<style>
  ul {
    list-style: none;
    margin: 0;
    padding: 0;
    font-size: 13px;
    line-height: 22px;
  }
  span {
    font-family: var(--font-mono);
    font-size: 12px;
    color: var(--ink-muted);
  }
  p {
    margin: 0;
    font-size: 13px;
    line-height: 18px;
    color: var(--ink-muted);
  }
  .bad {
    color: var(--ink);
    font-weight: 600;
  }
</style>
