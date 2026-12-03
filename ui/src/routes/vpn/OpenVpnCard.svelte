<!--
  @component
  OpenVPN client (#53): an install card for openvpn-mbedtls (`orbo.packages`). Orbo does not import
  .ovpn files itself yet; once the package is there, the card points to LuCI's OpenVPN page.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import { loadLuci, luci } from '$lib/luci-status.svelte';
  import FeatureGate from '$lib/states/FeatureGate.svelte';

  // luci links (#222)
  loadLuci();
</script>

<FeatureGate
  feature="openvpn"
  learnMore="https://openwrt.org/docs/guide-user/services/vpn/openvpn/client-luci"
>
  <Card title={t('vpn.ovpn.title')} class="ovpn">
    <EmptyState icon="vpn" title={t('vpn.ovpn.ready')} body={t('vpn.ovpn.readyText')}>
      {#snippet action()}
        {#if luci.installed}
          <Button
            icon="external"
            href={luci.page(
              'admin/vpn/openvpn',
              'https://openwrt.org/docs/guide-user/services/vpn/openvpn/client-luci',
            )}
            target="_blank"
          >
            {t('vpn.ovpn.luci')}
          </Button>
        {/if}
      {/snippet}
    </EmptyState>
  </Card>
</FeatureGate>
