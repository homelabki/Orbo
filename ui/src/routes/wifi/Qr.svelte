<!--
  @component
  A QR code to join a Wi-Fi network, drawn locally ($lib/qr, no network). Dark modules on a white
  plate in both themes so every phone camera reads it.
-->
<script lang="ts">
  import { encodeQr, qrPath } from '$lib/qr';
  import { wifiPayload } from '../setup/wifi/qr';

  interface Props {
    ssid: string;
    encryption: string;
    password?: string;
    hidden?: boolean;
    /** Accessible name, e.g. "QR code to join Orbo-Home". */
    label: string;
    size?: number;
  }

  let { ssid, encryption, password, hidden = false, label, size = 120 }: Props = $props();

  const code = $derived.by(() => {
    let p = wifiPayload(ssid, encryption, password);
    if (hidden) p = p.replace(/;;$/, ';H:true;;');
    return encodeQr(p)!;
  });
  const box = $derived(code.size + 8);
</script>

<svg
  class="qr"
  role="img"
  aria-label={label}
  width={size}
  height={size}
  viewBox="0 0 {box} {box}"
  shape-rendering="crispEdges"
>
  <rect width={box} height={box} fill="#fff" />
  <path d={qrPath(code)} fill="#000" />
</svg>

<style>
  .qr {
    display: block;
    flex-shrink: 0;
    border-radius: var(--radius-md);
    border: 1px solid var(--border);
  }
</style>
