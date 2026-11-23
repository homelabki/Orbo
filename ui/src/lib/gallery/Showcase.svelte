<!--
  @component
  Every base component with fixture data from the demo router "Orbo Home". Rendered once per theme by Gallery.
-->
<script lang="ts">
  import AreaChart from '$lib/components/AreaChart.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import Logo from '$lib/components/Logo.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import PortPanel, { type Port } from '$lib/components/PortPanel.svelte';
  import QuickToggle from '$lib/components/QuickToggle.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import SearchBar from '$lib/components/SearchBar.svelte';
  import Select from '$lib/components/Select.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import Stat from '$lib/components/Stat.svelte';
  import Stepper from '$lib/components/Stepper.svelte';
  import Table from '$lib/components/Table.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toast from '$lib/components/Toast.svelte';
  import Toggle from '$lib/components/Toggle.svelte';

  let { theme }: { theme: string } = $props();

  let guest = $state(true);
  let pause = $state(false);
  let ads = $state(true);
  let vpn = $state(true);
  let guestNet = $state(true);
  let step = $state(2);
  let password = $state('maple-harbor-7319');
  let ip = $state('192.168.1.1');

  let ports: Port[] = $state([
    { label: '1', role: 'wan', speed: '1 Gbps' },
    { label: '2', role: 'wan2', speed: '1 Gbps' },
    { label: '3', role: 'lan', speed: '2.5 Gbps', here: true },
    { label: '4', role: 'lan', speed: '1 Gbps', selected: true },
    { label: '5', role: 'iot', speed: '100 Mbps' },
    { label: '6', role: 'guest', link: 'down' },
  ]);
  const selectPort = (p: Port) => ports.forEach((x) => (x.selected = x.label === p.label));

  const steps = [
    'Welcome',
    'Admin password',
    'Port roles',
    'Internet',
    'LAN',
    'Wi-Fi',
    'System',
    'Review & apply',
  ];

  interface Client {
    id: string;
    name: string;
    ip: string;
    mac: string;
    network: 'lan' | 'guest' | 'iot';
    rate: string;
    online: boolean;
  }
  const clients: Client[] = [
    {
      id: 'a',
      name: 'Pixel 7',
      ip: '192.168.1.20',
      mac: '3C:22:FB:90:11:AE',
      network: 'lan',
      rate: '12.4 Mbps',
      online: true,
    },
    {
      id: 'b',
      name: 'Living room TV',
      ip: '192.168.1.31',
      mac: 'A4:5E:60:D2:7F:01',
      network: 'lan',
      rate: '28.1 Mbps',
      online: true,
    },
    {
      id: 'c',
      name: 'Thermostat',
      ip: '192.168.30.12',
      mac: '18:B4:30:2C:9A:44',
      network: 'iot',
      rate: '0.1 Mbps',
      online: true,
    },
    {
      id: 'd',
      name: 'Visitor laptop',
      ip: '192.168.20.7',
      mac: 'F0:18:98:6B:33:C2',
      network: 'guest',
      rate: '—',
      online: false,
    },
  ];
  let sortKey = $state('name');
  let sortDir: 'asc' | 'desc' = $state('asc');
  let selected = $state('b');
  const sorted = $derived(
    [...clients].sort((a, b) => {
      const r = String(a[sortKey as keyof Client]).localeCompare(String(b[sortKey as keyof Client]));
      return sortDir === 'asc' ? r : -r;
    }),
  );
  function sort(key: string) {
    sortDir = sortKey === key && sortDir === 'asc' ? 'desc' : 'asc';
    sortKey = key;
  }

  const wave = (base: number, amp: number, phase: number) =>
    Array.from({ length: 30 }, (_, i) =>
      Math.round(base + amp * Math.sin(i / 3 + phase) + ((i * 7) % 5) * amp * 0.1),
    );
</script>

<div class="grid">
  <h2 class="text-title">{theme === 'dark' ? 'Dark' : 'Light'}</h2>

  <Card title="Buttons">
    <div class="row">
      <Button variant="primary">Apply changes</Button>
      <Button>Discard</Button>
      <Button variant="ghost" iconEnd="chevron-right">Advanced details</Button>
      <Button variant="danger-quiet">Revert now</Button>
      <Button variant="danger">Factory reset</Button>
    </div>
    <div class="row">
      <Button variant="primary" size="lg" iconEnd="chevron-right">Next: Internet</Button>
      <Button size="sm" icon="refresh">Refresh</Button>
      <Button iconOnly icon="bell">Notifications</Button>
      <Button variant="primary" disabled>Keep changes</Button>
      <Button variant="ghost" href="#gallery" icon="external">Open LuCI</Button>
    </div>
  </Card>

  <Card title="Badges and roles" meta="status never by color alone">
    <div class="row">
      <Badge>Wired</Badge>
      <Badge tone="info">New</Badge>
      <Badge tone="success">Online</Badge>
      <Badge tone="warning">Standby</Badge>
      <Badge tone="danger">Blocked</Badge>
    </div>
    <div class="row">
      <RoleTag role="wan" />
      <RoleTag role="wan2" />
      <RoleTag role="lan" />
      <RoleTag role="guest" />
      <RoleTag role="iot">VLAN 30</RoleTag>
      <RoleTag role="off" />
    </div>
  </Card>

  <Banner tone="info" title="2 changes waiting.">
    Wi-Fi password and Guest port.
    {#snippet actions()}
      <Button size="sm">Discard</Button>
      <Button size="sm" variant="primary">Review and apply</Button>
    {/snippet}
  </Banner>
  <Banner tone="success" title="Backup internet is ready.">Cable takes over if Fiber goes down.</Banner>
  <Banner tone="warning" title="You are connected through this port.">
    Changing its role may disconnect this page until you plug into a LAN port.
  </Banner>
  <Banner tone="danger" title="No internet on Cable.">
    Orbo could not reach the internet over Cable. Check that the modem is on, then press Retry.
    {#snippet actions()}<Button size="sm" variant="danger-quiet" icon="refresh">Retry</Button>{/snippet}
  </Banner>

  <div class="quick">
    <QuickToggle
      title="Guest Wi-Fi"
      subtitle="Orbo-Guest · 4 devices"
      icon="guest"
      tone="warning"
      bind:checked={guest}
    />
    <QuickToggle
      title="Pause kids"
      subtitle="2 devices · next pause 21:00"
      icon="pause"
      bind:checked={pause}
    />
    <QuickToggle
      title="Ad blocking"
      subtitle="1,204 blocked today"
      icon="firewall"
      tone="success"
      bind:checked={ads}
    />
    <QuickToggle title="VPN server" subtitle="1 phone connected" icon="vpn" tone="iot" bind:checked={vpn} />
    <QuickToggle title="Smart queue" subtitle="Needs sqm-scripts" icon="qos" tone="iot">
      {#snippet action()}<Button size="sm" variant="primary">Install</Button>{/snippet}
    </QuickToggle>
  </div>

  <Card title="Internet" meta="Fiber · Cable on standby">
    {#snippet action()}<Button variant="ghost" size="sm" iconEnd="chevron-right">Details</Button>{/snippet}
    <div class="stats">
      <Stat label="Download now" value="312 Mbps" sub="of 940 Mbps" />
      <Stat label="Upload now" value="48 Mbps" sub="of 320 Mbps" />
      <Stat label="Devices online" value="24" sub="19 Wi-Fi · 5 wired" />
      <Stat label="Status" value="Online" tone="success" sub="Up 12 d 4 h" />
    </div>
    <AreaChart
      label="Download and upload over the last hour"
      series={[
        { name: 'Download', values: wave(300, 90, 0), current: '312 Mbps' },
        { name: 'Upload', values: wave(50, 20, 1), current: '48 Mbps' },
      ]}
      xLabels={['60 min', '45', '30', '15', 'Now']}
    />
  </Card>

  <Card title="System">
    <div class="meters">
      <span>CPU</span><Meter value={18} label="CPU" /><span class="num">18%</span>
      <span>Memory</span><Meter value={41} label="Memory" /><span class="num">41%</span>
      <span>Storage</span><Meter value={86} label="Storage" tone="warning" /><span class="num">86%</span>
      <span>Signal</span><Meter value={72} label="Signal" tone="success" /><span class="num">72%</span>
    </div>
  </Card>

  <Card title="Ports" meta="Orbo Home">
    <PortPanel {ports} onSelect={selectPort} caption="Orbo Home · rear panel" />
    <PortPanel ports={ports.map((p) => ({ ...p, selected: false }))} size="sm" />
  </Card>

  <Card title="Forms">
    <TextField label="Router IP address" mono bind:value={ip} hint="Devices use this to reach Orbo." />
    <TextField
      label="DHCP start"
      mono
      value="192.168.2.10"
      error="Use an address from 192.168.1.2 to 192.168.1.254."
    />
    <TextField label="Wi-Fi password" type="password" bind:value={password} strength={4} icon="vpn" />
    <TextField label="Lease time" value="12" suffix="hours" inputmode="numeric" />
    <Select label="Channel width" options={['20 MHz', '40 MHz', '80 MHz', '160 MHz']} value="80 MHz" />
    <Select label="Time zone" options={['Europe/Paris']} disabled hint="Set by the router's location." />
    <Toggle
      label="Guest network"
      description="Visitors get internet but cannot see your devices."
      bind:checked={guestNet}
    />
    <Toggle label="Smart-home network" size="lg" />
    <Toggle label="Remote access" description="Needs a VPN first." disabled />
    <SearchBar />
  </Card>

  <Card title="Clients" meta="24 online">
    <Table
      caption="Clients"
      columns={[
        { key: 'name', label: 'Name', sortable: true },
        { key: 'network', label: 'Network' },
        { key: 'ip', label: 'IP address', mono: true, sortable: true },
        { key: 'mac', label: 'MAC', mono: true, muted: true },
        { key: 'rate', label: 'Rate', align: 'right', numeric: true },
      ]}
      rows={sorted}
      {sortKey}
      {sortDir}
      onSort={sort}
      selectedKey={selected}
      onRowClick={(r) => (selected = r.id)}
    >
      {#snippet cell({ row, column, value })}
        {#if column.key === 'name'}
          {row.name}
          <Badge tone={row.online ? 'success' : 'neutral'}>{row.online ? 'Online' : 'Offline'}</Badge>
        {:else if column.key === 'network'}
          <RoleTag role={row.network} />
        {:else}
          {value}
        {/if}
      {/snippet}
    </Table>
    <Table columns={[{ key: 'name', label: 'Rule' }]} rows={[{ id: 1, name: 'Allow game server' }]} dense />
  </Card>

  <Card title="Setup wizard">
    <div class="wizard">
      <Stepper {steps} current={step} onSelect={(i) => (step = i)} />
      <Stepper {steps} current={step} orientation="horizontal" />
      <div class="row">
        <Button disabled={step === 0} onclick={() => (step -= 1)}>Back</Button>
        <Button variant="primary" disabled={step === steps.length - 1} onclick={() => (step += 1)}>
          Next
        </Button>
      </div>
    </div>
  </Card>

  <Card title="Port forwards">
    <EmptyState
      icon="firewall"
      title="No port forwards yet"
      body="Add one to reach a game server or camera from outside."
    >
      {#snippet action()}<Button variant="primary" icon="plus">Add a port forward</Button>{/snippet}
    </EmptyState>
  </Card>

  <Card title="Loading">
    <div class="stats">
      <Skeleton height="64px" radius="var(--radius-md)" />
      <Skeleton height="64px" radius="var(--radius-md)" />
    </div>
    <Skeleton lines={3} />
  </Card>

  <div class="toasts">
    <Toast title="Saved" body="Living room TV renamed." onDismiss={() => {}} />
    <Toast title="Device blocked" tone="warning" body="Visitor laptop cannot connect.">
      {#snippet action()}<Button size="sm" variant="ghost">Undo</Button>{/snippet}
    </Toast>
  </div>

  <Card title="Logo">
    <div class="row">
      <Logo size={16} />
      <Logo size={32} />
      <Logo size={32} withName />
      <span class="mono-logo"><Logo size={32} tone="mono" withName cutout="var(--surface-sunken)" /></span>
    </div>
  </Card>
</div>

<style>
  .grid {
    display: flex;
    flex-direction: column;
    gap: var(--space-4);
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: var(--space-2);
  }
  .quick {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(240px, 1fr));
    gap: var(--space-4);
  }
  .stats {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(130px, 1fr));
    gap: var(--space-2);
  }
  .meters {
    display: grid;
    grid-template-columns: auto 1fr auto;
    align-items: center;
    gap: var(--space-2) var(--space-3);
    color: var(--ink-muted);
  }
  .num {
    font-variant-numeric: tabular-nums;
    color: var(--ink);
  }
  .wizard {
    display: flex;
    flex-direction: column;
    gap: var(--space-5);
  }
  .toasts {
    display: flex;
    flex-direction: column;
    gap: var(--space-2);
  }
  .mono-logo {
    display: inline-flex;
    padding: var(--space-2);
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
    color: var(--ink);
  }
</style>
