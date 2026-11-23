import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import type { WizardInternet, WizardUplink } from '$api';
import { ok } from '../../../api/errors';
import { backend, resetDemo } from '../../../mock/backend';
import { resetDraft, setSection } from '../draft.svelte';
import Internet from '../steps/Internet.svelte';
import {
  cleanUplink,
  defaultDual,
  internetErrors,
  issueMessage,
  probeCache,
  suggestMode,
  withProto,
  wwanErrors,
} from './plan';

describe('internet plan', () => {
  it('suggests a mode from the port roles', () => {
    expect(suggestMode({ wan: 'wan', lan1: 'wan2', lan2: 'lan' })).toBe('dual');
    expect(suggestMode({ wan: 'wan', lan1: 'lan' })).toBe('single');
    expect(suggestMode({ eth0: 'lan', eth1: 'lan' })).toBe('wwan');
  });

  it('keeps typed values across types but sends only the chosen one', () => {
    const u: WizardUplink = { interface: 'wan', name: 'Fiber', proto: 'dhcp' };
    const p = { ...withProto(u, 'pppoe'), pppoe: { username: 'u', password: 'p', vlan: 35 } };
    const back = withProto(withProto(p, 'static'), 'pppoe');
    expect(back.pppoe).toEqual({ username: 'u', password: 'p', vlan: 35 });
    expect(cleanUplink(withProto(back, 'dhcp'))).toEqual({ interface: 'wan', name: 'Fiber', proto: 'dhcp' });
  });

  it('checks uplinks, the Wi-Fi uplink and the ports a mode needs', () => {
    const v: WizardInternet = {
      mode: 'dual',
      uplinks: [
        { interface: 'wan', proto: 'pppoe', pppoe: { username: '', password: 'x', vlan: 5000 } },
        {
          interface: 'wan2',
          proto: 'static',
          static: { address: '1.2.3', mask: 33, gateway: '', dns: ['x'] },
        },
      ],
      dual: defaultDual(),
    };
    expect(internetErrors(v, { wan: 'wan', lan1: 'lan' })).toEqual({
      'internet.mode': { code: 'no-port', params: { id: 'wan2' } },
      'internet.uplinks.0.pppoe.username': { code: 'required' },
      'internet.uplinks.0.pppoe.vlan': { code: 'out-of-range' },
      'internet.uplinks.1.static.address': { code: 'bad-value' },
      'internet.uplinks.1.static.mask': { code: 'out-of-range' },
      'internet.uplinks.1.static.gateway': { code: 'required' },
      'internet.uplinks.1.static.dns.0': { code: 'bad-value' },
    });
    expect(
      wwanErrors({
        radio: 'radio0',
        ssid: 'N',
        hidden: false,
        encryption: 'psk2',
        key: 'short',
        backup: false,
      }),
    ).toEqual({
      'internet.wwan.key': { code: 'too-short', params: { count: 5 } },
    });
    expect(issueMessage('internet.uplinks.1.pppoe.vlan', { code: 'out-of-range' })).toBe(
      'Use a VLAN ID from 1 to 4094.',
    );
    expect(issueMessage('internet.uplinks.0.static.dns.1', { code: 'bad-value' })).toMatch(
      /not a valid address/,
    );
  });
});

describe('Internet step', () => {
  let draft: WizardInternet | undefined;
  let valid = false;
  let next: (() => boolean | Promise<boolean>) | null = null;
  let mode: string | undefined;
  let went: string | undefined;

  function mount(start?: WizardInternet) {
    draft = start;
    render(Internet, {
      draft: start,
      mode: 'router',
      onChange: (v: WizardInternet) => (draft = v),
      onValid: (v: boolean) => (valid = v),
      setMode: (m: string) => (mode = m),
      goTo: (id: string) => (went = id),
      registerNext: (h: (() => boolean | Promise<boolean>) | null) => (next = h),
      setView: () => {},
    } as never);
  }
  const field = (label: string) => screen.getByLabelText(label) as HTMLInputElement;
  const radio = (name: string | RegExp) => screen.getAllByRole('radio', { name })[0]!;

  beforeEach(async () => {
    resetDemo();
    sessionStorage.clear();
    resetDraft();
    probeCache.clear();
    valid = false;
    next = null;
    mode = went = undefined;
    await backend.session.login('root', 'demo');
  });
  afterEach(async () => {
    cleanup();
    vi.restoreAllMocks();
    await backend.session.logout();
  });

  it('suggests two connections and shows what answered on DHCP', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    expect(radio('Two connections').getAttribute('aria-checked')).toBe('true');
    expect(draft).toMatchObject({
      mode: 'dual',
      uplinks: [
        { interface: 'wan', name: 'Fiber', proto: 'dhcp' },
        { interface: 'wan2', name: 'Cable', proto: 'dhcp' },
      ],
      dual: { policy: 'failover' },
    });
    await screen.findByText('Fiber ONT answered on DHCP:');
    expect(screen.getByText('84.12.53.201')).toBeTruthy();
    expect(screen.getByText('Gateway 84.12.53.1 · IPv6 /56')).toBeTruthy();
    expect(screen.getByText('Cable modem answered on DHCP:')).toBeTruthy();
    // No modem in the demo: 4G is offered but cannot be picked.
    expect((radio('4G modem') as HTMLButtonElement).disabled).toBe(true);
    expect(screen.getAllByText('4G: no modem detected')).toHaveLength(2);
    expect(
      screen.getByText('Fiber will be used first and Cable takes over if it stops working.'),
    ).toBeTruthy();
  });

  it('offers 4G when a modem is detected', async () => {
    vi.spyOn(backend.wan, 'status').mockResolvedValue(
      ok({ uplinks: [], modems: [{ device: '/sys/usb/2-1', model: 'Quectel EC25' }] }),
    );
    mount();
    await waitFor(() => expect(valid).toBe(true));
    await fireEvent.click(radio('4G modem'));
    expect(screen.getByText('Modem found: Quectel EC25.')).toBeTruthy();
    expect(valid).toBe(false);
    await fireEvent.input(field('APN'), { target: { value: 'internet' } });
    expect(draft?.uplinks[0]).toEqual({
      interface: 'wan',
      name: 'Fiber',
      proto: 'modem',
      modem: { device: '/sys/usb/2-1', apn: 'internet' },
    });
    expect(valid).toBe(true);
  });

  it('takes PPPoE with a VLAN ID, checked as you go', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    await fireEvent.click(radio('Single connection'));
    expect(draft?.mode).toBe('single');
    expect(draft?.dual).toBeUndefined();
    await fireEvent.click(radio('PPPoE'));
    expect(valid).toBe(false);
    await fireEvent.focusOut(field('PPPoE user name'));
    expect(screen.getByText('Type the user name from your provider.')).toBeTruthy();
    await fireEvent.input(field('PPPoE user name'), { target: { value: 'fti/abc' } });
    await fireEvent.input(field('PPPoE password'), { target: { value: 'secret' } });
    await fireEvent.input(field('VLAN ID (optional)'), { target: { value: '5000' } });
    await fireEvent.focusOut(field('VLAN ID (optional)'));
    expect(screen.getByText('Use a VLAN ID from 1 to 4094.')).toBeTruthy();
    await fireEvent.input(field('VLAN ID (optional)'), { target: { value: '35' } });
    expect(valid).toBe(true);
    expect(draft?.uplinks).toEqual([
      {
        interface: 'wan',
        name: 'Fiber',
        proto: 'pppoe',
        pppoe: { username: 'fti/abc', password: 'secret', vlan: 35 },
      },
    ]);
    expect(screen.getByText(/option device 'wan.35'/)).toBeTruthy();
    expect(await next!()).toBe(true);
  });

  it('moves between modes with the arrow keys', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    const dual = radio('Two connections');
    dual.focus();
    await fireEvent.keyDown(dual, { key: 'ArrowRight' });
    expect(radio('Join a Wi-Fi network').getAttribute('aria-checked')).toBe('true');
    await waitFor(() => expect(document.activeElement).toBe(radio('Join a Wi-Fi network')));
  });

  it('joins an upstream Wi-Fi', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    await fireEvent.click(radio('Join a Wi-Fi network'));
    expect(valid).toBe(false);
    await fireEvent.click(await screen.findByRole('radio', { name: /Neighbour-5G/ }));
    await fireEvent.input(field('Password for Neighbour-5G'), { target: { value: 'garden-gate-1984' } });
    expect(valid).toBe(true);
    expect(draft).toEqual({
      mode: 'wwan',
      uplinks: [],
      wwan: {
        radio: 'radio0',
        ssid: 'Neighbour-5G',
        hidden: false,
        encryption: 'psk2',
        key: 'garden-gate-1984',
        backup: false,
      },
    });
    expect((screen.getByRole('radio', { name: /FreeWifi_secure/ }) as HTMLInputElement).disabled).toBe(true);
  });

  it('sends a port-less mode back to Port roles', async () => {
    setSection('ports', {
      roles: { wan: 'wan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'iot', lan5: 'guest' },
    });
    mount();
    await waitFor(() => expect(valid).toBe(true));
    expect(radio('Single connection').getAttribute('aria-checked')).toBe('true');
    await fireEvent.click(radio('Two connections'));
    expect(valid).toBe(false);
    expect(screen.getByText('Two connections need a Backup internet port.')).toBeTruthy();
    await fireEvent.click(screen.getByRole('button', { name: 'Go to Port roles' }));
    expect(went).toBe('ports');
  });

  it('switches to mesh node mode on Next', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    const before = draft;
    await fireEvent.click(radio('Mesh node'));
    expect(screen.getByText('This router becomes a mesh node.')).toBeTruthy();
    expect(draft).toBe(before);
    expect(await next!()).toBe(false);
    expect(mode).toBe('meshNode');
  });

  it('keeps the draft and maps the router’s issues to fields', async () => {
    mount({
      mode: 'single',
      uplinks: [
        {
          interface: 'wan',
          proto: 'static',
          static: { address: '84.12.53.201', mask: 22, gateway: '84.12.53.1', dns: [] },
        },
      ],
    });
    await waitFor(() => expect(valid).toBe(true));
    expect(field('IP address').value).toBe('84.12.53.201');
    vi.spyOn(backend.wizard, 'validate').mockResolvedValue(
      ok({
        valid: false,
        errors: [{ step: 'internet', field: 'internet.uplinks.0.static.gateway', code: 'outside-subnet' }],
        warnings: [],
        changes: [],
      }),
    );
    expect(await next!()).toBe(false);
    expect(screen.getByText('The gateway must be in the same network as the IP address.')).toBeTruthy();
    expect(document.activeElement).toBe(field('Gateway'));
  });
});
