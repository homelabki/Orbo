<!--
  @component
  A QR code drawn in the browser as SVG ($lib/qr), dark modules on white in both themes (scanners
  need the contrast), with a 4-module quiet zone. `label` is the accessible name.

    <QrCode text={config} label="QR code for Sam's tablet" />
-->
<script lang="ts">
  import { encodeQr, qrPath, type Ecc } from '$lib/qr';

  interface Props {
    text: string;
    label: string;
    ecc?: Ecc;
    /** Rendered width and height in px. */
    size?: number;
    class?: string;
  }

  let { text, label, ecc = 'M', size = 180, class: cls }: Props = $props();

  const code = $derived(encodeQr(text, ecc));
  const box = $derived(code ? code.size + 8 : 0);
</script>

{#if code}
  <svg
    class={['qr', cls]}
    role="img"
    aria-label={label}
    width={size}
    height={size}
    viewBox="0 0 {box} {box}"
    shape-rendering="crispEdges"
    data-version={code.version}
  >
    <rect width={box} height={box} fill="#fff" />
    <path d={qrPath(code)} fill="#000" />
  </svg>
{/if}

<style>
  .qr {
    display: block;
    flex-shrink: 0;
    border-radius: var(--radius-md);
    border: 1px solid var(--border-strong);
  }
</style>
