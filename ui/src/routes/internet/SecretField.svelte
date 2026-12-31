<!--
  @component
  A password or token field with a Show / Hide button.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import TextField from '$lib/components/TextField.svelte';

  interface Props {
    label: string;
    value: string;
    hint?: string;
    error?: string;
    id?: string;
    autocomplete?: 'off' | 'new-password' | 'current-password';
  }

  let { label, value = $bindable(''), hint, error, id, autocomplete = 'off' }: Props = $props();
  let show = $state(false);
</script>

<TextField
  {label}
  {id}
  bind:value
  {hint}
  {error}
  type={show ? 'text' : 'password'}
  {autocomplete}
  spellcheck="false"
  mono
>
  {#snippet end()}
    <Button
      variant="ghost"
      size="sm"
      iconOnly
      icon={show ? 'eye-off' : 'eye'}
      aria-pressed={show}
      onclick={() => (show = !show)}
    >
      {t('internet.show', { what: label })}
    </Button>
  {/snippet}
</TextField>
