<!--
  @component
  "Why isn't it working?" for one device (#357): the first thing that can explain it, from what the router knows
  (blocked, paused, offline, no address, weak Wi-Fi, a low limit), and the Internet check for the rest.
-->
<script lang="ts">
  import type { Client, ParentalStatus, WifiVerdict } from '$api';
  import { t } from '$i18n';
  import { clockTime } from '$lib/apply/format';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import { href } from '$lib/router.svelte';
  import { diagnose } from './diagnose';

  interface Props {
    c: Client;
    parental: ParentalStatus | undefined;
    wifi: WifiVerdict | undefined;
    now: number;
  }
  let { c, parental, wifi, now }: Props = $props();
  const d = $derived(diagnose(c, parental, wifi, now));
  const lineToo = $derived(['ok', 'soon', 'weak', 'limited'].includes(d.id));
</script>

<Card title={t('clients.check.title')}>
  <p>{t(`clients.check.${d.id}`, { name: c.name, time: 'at' in d ? clockTime(d.at) : '' })}</p>
  {#if d.id === 'paused' || d.id === 'paused-until' || d.id === 'soon'}
    <p><a href={href('/parental')}>{t('clients.detail.parental')}</a></p>
  {/if}
  {#if lineToo}
    <div><Button href={href('/internet?check=1')}>{t('clients.check.line')}</Button></div>
  {/if}
</Card>

<style>
  p {
    margin: 0;
  }
</style>
