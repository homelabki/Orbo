// Real backend: the Backend interface over JSON-RPC to rpcd. Wire calls are listed in docs/api.md.
import type { Backend } from './contract';
import { map, ok, type Result } from './errors';
import { NULL_SESSION, Rpc } from './rpc';
import type {
  Account, // accounts (#257)
  ApplyStatus,
  AssocStation,
  Client,
  EventFilter,
  LogEntry, // logs (#62)
  Feature,
  NetworkInterface,
  PendingChange,
  PortInfo,
  PortRoles,
  Session,
  SessionAcl, // accounts (#257)
  SpeedtestResult, // speedtest (#61)
  TimeZone,
  TvService, // TV box port (#425)
  UciConfig,
  UciSection,
  // wifi scan (#45)
  WifiAdvice,
  WifiRadioScan,
  WizardPlan,
  WwanScanResult,
} from './types';

const STORE_KEY = 'orbo.session';
/** Idle timeout requested at login (seconds). Any call refreshes it. */
const SESSION_TIMEOUT = 1800;
/** wifi scan (#45): a scan takes a few seconds per radio, run one after the other. */
const WIFI_SCAN_TIMEOUT_MS = 45_000;

function stored(): string | null {
  try {
    return sessionStorage.getItem(STORE_KEY);
  } catch {
    return null;
  }
}
function store(sid: string | null) {
  try {
    if (sid) sessionStorage.setItem(STORE_KEY, sid);
    else sessionStorage.removeItem(STORE_KEY);
  } catch {
    /* private mode: the session lives in memory only */
  }
}

/** wifi scan (#45): only the arguments that are set. */
function wifiArgs(radio?: string, opts?: { force?: boolean }): Record<string, unknown> {
  return { ...(radio ? { radio } : {}), ...(opts?.force ? { force: true } : {}) };
}

/** events (#63): `orbo.events list` arguments; `type` is always an array on the wire. */
export function eventArgs(f: EventFilter): Record<string, unknown> {
  const a: Record<string, unknown> = {};
  if (f.type !== undefined) a.type = Array.isArray(f.type) ? f.type : [f.type];
  if (f.client) a.client = f.client;
  if (f.since) a.since = f.since;
  if (f.limit) a.limit = f.limit;
  return a;
}

const unixNow = () => Math.floor(Date.now() / 1000);

export function createRouterBackend(rpc = new Rpc()): Backend {
  rpc.session = stored() ?? NULL_SESSION;
  const call = rpc.call.bind(rpc);
  const expiredHandlers = new Set<() => void>();
  rpc.onSessionExpired = () => {
    store(null);
    expiredHandlers.forEach((h) => h());
  };
  const status = (method: string, args: object = {}) => call<ApplyStatus>('orbo.apply', method, args);
  const empty = (r: Result<unknown>): Result<void> => map(r, () => undefined);

  return {
    kind: 'router',

    session: {
      async login(username, password, opts) {
        rpc.session = NULL_SESSION;
        const timeout = opts?.timeout ?? SESSION_TIMEOUT;
        const r = await call<Session>('session', 'login', { username, password, timeout });
        if (r.ok) {
          rpc.session = r.data.ubus_rpc_session;
          store(rpc.session);
        }
        return r;
      },
      async logout() {
        const r = await call('session', 'destroy');
        rpc.session = NULL_SESSION;
        store(null);
        return empty(r);
      },
      async resume() {
        if (rpc.session === NULL_SESSION) return ok(false);
        // Granted to every Orbo account, family (#263) included.
        const r = await call<{ access: boolean }>('session', 'access', {
          scope: 'ubus',
          object: 'session',
          function: 'access',
        });
        if (!r.ok) return r.error.kind === 'session-expired' ? ok(false) : r;
        return ok(r.data.access === true);
      },
      onExpired(handler) {
        expiredHandlers.add(handler);
      },
      // accounts (#257): without an object, rpcd answers the session's whole grant table.
      acl: () => call<SessionAcl>('session', 'access'),
    },

    system: {
      board: () => call('system', 'board'),
      info: () => call('system', 'info'),
      reboot: async () => empty(await call('system', 'reboot')),
    },

    uci: {
      get: async (config) =>
        map(await call<{ values: UciConfig }>('uci', 'get', { config }), (d) => d.values),
      section: async (config, section) =>
        map(await call<{ values: UciSection }>('uci', 'get', { config, section }), (d) => d.values),
    },

    apply: {
      stage: (ops, label) => status('stage', label ? { ops, label } : { ops }),
      diff: async () => map(await call<{ changes: PendingChange[] }>('orbo.apply', 'diff'), (d) => d.changes),
      discard: () => status('discard'),
      apply: (timeout = 60) => status('apply', { timeout }),
      status: () => status('status'),
      keep: () => status('keep'),
      revert: () => status('revert'),
      // reconnect token (#237)
      reconnectToken: () => call<{ token: string; expires_in: number }>('orbo.apply', 'reconnectToken'),
      reconnect: (token, action) =>
        call<ApplyStatus>('orbo.apply', 'reconnect', { token, action }, { session: NULL_SESSION }),
    },

    network: {
      interfaces: async () =>
        map(await call<{ interface: NetworkInterface[] }>('network.interface', 'dump'), (d) => d.interface),
      devices: () => call('network.device', 'status'),
    },

    wireless: {
      status: () => call('network.wireless', 'status'),
      info: (device) => call('iwinfo', 'info', { device }),
      stations: async (device) =>
        map(await call<{ results: AssocStation[] }>('iwinfo', 'assoclist', { device }), (d) => d.results),
    },

    // wifi scan (#45)
    wifi: {
      scan: async (radio, opts) =>
        map(
          await call<{ radios: WifiRadioScan[] }>('orbo.wifi', 'scan', wifiArgs(radio, opts), {
            timeoutMs: WIFI_SCAN_TIMEOUT_MS,
          }),
          (d) => d.radios,
        ),
      advise: async (radio, opts) =>
        map(
          await call<{ radios: WifiAdvice[] }>('orbo.wifi', 'advise', wifiArgs(radio, opts), {
            timeoutMs: WIFI_SCAN_TIMEOUT_MS,
          }),
          (d) => d.radios,
        ),
      quality: () => call('orbo.wifi', 'quality'),
      qualityOf: (mac) => call('orbo.wifi', 'quality', { mac }),
    },

    /* logs (#62) */
    logs: {
      read: async (lines) =>
        map(
          await call<{ log?: LogEntry[] }>('log', 'read', {
            ...(lines ? { lines } : {}),
            stream: false,
            oneshot: true,
          }),
          (d) => d.log ?? [],
        ),
    },

    /* settings (#64) */
    admin: {
      status: () => call('orbo.admin', 'status'),
      setPassword: (password) => call('orbo.admin', 'setPassword', { password }),
      setSsh: (keyOnly) => call('orbo.admin', 'setSsh', { key_only: keyOnly }),
    },

    hosts: {
      leases: () => call('luci-rpc', 'getDHCPLeases'),
      hints: () => call('luci-rpc', 'getHostHints'),
    },

    features: {
      list: async () =>
        map(await call<{ features: Feature[] }>('orbo.packages', 'features'), (d) => d.features),
      // #221: the simulated install may fetch the package lists first (cold after a reboot).
      install: (id) => call('orbo.packages', 'install', { feature: id }, { timeoutMs: 60_000 }),
      job: (id) => call('orbo.packages', 'job', { id }),
    },

    // clients (#40)
    clients: {
      list: async () => map(await call<{ clients: Client[] }>('orbo.clients', 'list'), (d) => d.clients),
      get: (mac) => call('orbo.clients', 'get', { mac }),
      rename: (mac, name) => call('orbo.clients', 'rename', { mac, name }),
      setFixedIp: (mac, ip, label) =>
        call('orbo.clients', 'setFixedIp', { mac, ip: ip ?? '', ...(label ? { label } : {}) }),
      block: (mac, label) => call('orbo.clients', 'block', { mac, ...(label ? { label } : {}) }),
      unblock: (mac, label) => call('orbo.clients', 'unblock', { mac, ...(label ? { label } : {}) }),
      setLimits: (mac, { down = 0, up = 0 }, label) =>
        call('orbo.clients', 'setLimits', {
          mac,
          down: Math.round(down),
          up: Math.round(up),
          ...(label ? { label } : {}),
        }),
      wake: (mac) => call('orbo.clients', 'wake', { mac }),
      // access points (#346)
      setAccessPoint: (mac, ap) =>
        call('orbo.clients', 'setAccessPoint', ap === null ? { mac } : { mac, ap }),
    },
    // /clients (#40)
    /* packages (#68) */
    packages: {
      status: () => call('orbo.packages', 'status', {}, { timeoutMs: 30_000 }),
      list: (o) => call('orbo.packages', 'list', { ...o }, { timeoutMs: 30_000 }),
      add: (names) => call('orbo.packages', 'add', { packages: names }, { timeoutMs: 60_000 }),
      remove: (names) => call('orbo.packages', 'remove', { packages: names }),
      upgrade: (names) => call('orbo.packages', 'upgrade', { packages: names ?? [] }, { timeoutMs: 30_000 }),
      update: () => call('orbo.packages', 'update'),
      job: (id) => call('orbo.packages', 'job', { id }),
      // self-update (#225): reads the feed index with apk, like status.
      self: () => call('orbo.packages', 'self', {}, { timeoutMs: 30_000 }),
      // install space (#210)
      estimate: (target) => call('orbo.packages', 'estimate', { ...target }, { timeoutMs: 60_000 }),
      // router packages (#403)
      wanted: () => call('orbo.packages', 'wanted'),
      want: (features) => call('orbo.packages', 'want', { features }),
    },

    // events (#63)
    events: {
      list: (filter = {}) => call('orbo.events', 'list', eventArgs(filter)),
      summary: (since) => call('orbo.events', 'summary', since ? { since } : {}),
    },

    // v0.2 First run ─────────────────────────────────────────────────────

    wizard: {
      status: () => call('orbo.wizard', 'status'),
      defaults: async () => map(await call<{ plan: WizardPlan }>('orbo.wizard', 'defaults'), (d) => d.plan),
      timezones: async () =>
        map(await call<{ zones: TimeZone[] }>('orbo.wizard', 'timezones'), (d) => d.zones),
      validate: (plan) => call('orbo.wizard', 'validate', { plan }),
      stage: (plan) => call('orbo.wizard', 'stage', { plan }),
      finish: () => call('orbo.wizard', 'finish'),
      restore: (archive) =>
        call('orbo.wizard', 'restore', typeof archive === 'string' ? { archive } : { upload: true }, {
          timeoutMs: 60_000,
        }),
    },

    ports: {
      list: async () => map(await call<{ ports: PortInfo[] }>('orbo.ports', 'list'), (d) => d.ports),
      getRoles: () =>
        call<{ roles: PortRoles; suggested: PortRoles; tv?: TvService }>('orbo.ports', 'getRoles'),
      setRoles: (roles, tv) => call('orbo.ports', 'setRoles', { roles, ...(tv ? { tv } : {}) }),
      // cable health (#393)
      health: () => call('orbo.ports', 'health'),
      resetHealth: (device, what) => call('orbo.ports', 'resetHealth', { device, what }),
    },

    wan: {
      status: () => call('orbo.wan', 'status'),
      detect: (device) => call('orbo.wan', 'detect', { device }, { timeoutMs: 30_000 }),
      wwanScan: async (radio) =>
        map(
          await call<{ results: WwanScanResult[] }>('orbo.wan', 'wwanScan', radio ? { radio } : {}, {
            timeoutMs: 30_000,
          }),
          (d) => d.results,
        ),
      wwanInfo: () => call('orbo.wan', 'wwanInfo'), // wwan band (#286)
      portalCheck: () => call('orbo.wan', 'portalCheck', {}, { timeoutMs: 30_000 }),
      portalWatch: () => call('orbo.wan', 'portalWatch'), // sign-in check (#291)
      portalOpen: () => call('orbo.wan', 'portalOpen'),
      portalClose: () => call('orbo.wan', 'portalClose'),
      quality: () => call('orbo.wan', 'quality'), // connection quality (#254)
      qualityLive: () => call('orbo.wan', 'qualityLive'), // live view (#308)
      setBridge: (enabled, fallback) =>
        call('orbo.wan', 'setBridge', fallback ? { enabled, fallback } : { enabled }),
      setUplink: (uplink, label) => call('orbo.wan', 'setUplink', label ? { uplink, label } : { uplink }), // #425
    },

    /* traffic (#41) */
    traffic: {
      summary: (opts) =>
        call('orbo.traffic', 'summary', opts?.limit === undefined ? {} : { limit: opts.limit }),
      series: (q = {}) => call('orbo.traffic', 'series', { ...q }),
      settings: () => call('orbo.traffic', 'settings'),
      configure: (s) => call('orbo.traffic', 'configure', { persist: s.persist }),
    },

    /* dns (#56) */
    dns: {
      status: () => call('orbo.dns', 'status'),
      log: (opts) => call('orbo.dns', 'log', opts?.limit === undefined ? {} : { limit: opts.limit }),
      stats: (opts) => call('orbo.dns', 'stats', { ...opts }), // statistics (#294)
      setUpstream: (u) => call('orbo.dns', 'setUpstream', { ...u }),
      setFiltering: (f) => call('orbo.dns', 'setFiltering', { ...f }),
      setLists: (lists) => call('orbo.dns', 'setLists', { lists }),
      setGroup: (tag, lists) => call('orbo.dns', 'setGroup', { tag, lists }),
      update: () => call('orbo.dns', 'update'),
    },

    /* parental (#58) */
    parental: {
      status: () => call('orbo.parental', 'status'),
      setGroup: (group) => call('orbo.parental', 'setGroup', { group }),
      deleteGroup: (id) => call('orbo.parental', 'deleteGroup', { id }),
      setSchedule: (schedule) => call('orbo.parental', 'setSchedule', { schedule }),
      deleteSchedule: (id) => call('orbo.parental', 'deleteSchedule', { id }),
      pause: (t) => call('orbo.parental', 'pause', { ...t }),
      resume: (t) => call('orbo.parental', 'resume', { ...t }),
      // family (#263)
      pauseGroup: (group, minutes) =>
        call('orbo.parental', 'pauseGroup', { group, ...(minutes ? { minutes } : {}) }),
      resumeGroup: (group) => call('orbo.parental', 'resumeGroup', { group }),
    },

    /* vpn (#54) */
    vpn: {
      status: () => call('orbo.vpn', 'status'),
      setServer: (s) => call('orbo.vpn', 'setServer', { ...s }),
      addPeer: (p) => call('orbo.vpn', 'addPeer', { ...p }),
      renewPeer: (id) => call('orbo.vpn', 'renewPeer', { id }), // vpn screen (#52)
      updatePeer: (p) => call('orbo.vpn', 'updatePeer', { ...p }),
      removePeer: (id) => call('orbo.vpn', 'removePeer', { id }),
      importClient: (c) => call('orbo.vpn', 'importClient', { ...c }),
      updateClient: (c) => call('orbo.vpn', 'updateClient', { ...c }),
      removeClient: (id) => call('orbo.vpn', 'removeClient', { id }),
    },

    /* speedtest (#61) */
    speedtest: {
      status: () => call('orbo.speedtest', 'status'),
      start: (opts) => call('orbo.speedtest', 'start', opts?.iface ? { iface: opts.iface } : {}),
      cancel: () => call('orbo.speedtest', 'cancel'),
      history: async (opts) =>
        map(
          await call<{ results: SpeedtestResult[] }>(
            'orbo.speedtest',
            'history',
            opts?.limit === undefined ? {} : { limit: opts.limit },
          ),
          (d) => d.results,
        ),
      settings: () => call('orbo.speedtest', 'settings'),
      configure: (s) => call('orbo.speedtest', 'configure', { persist: s.persist }),
      schedule: () => call('orbo.speedtest', 'schedule'),
      setSchedule: (s) => call('orbo.speedtest', 'setSchedule', { ...s }),
    },

    /* upnp (#51) */
    upnp: {
      status: () => call('orbo.upnp', 'status'),
      clear: () => call('orbo.upnp', 'clear'),
    },

    /* casting and printers (#362) */
    reflector: {
      status: () => call('orbo.reflector', 'status'),
    },
    /* what is open (#396) */
    exposure: {
      status: () => call('orbo.exposure', 'status'),
    },

    /* storage (#77) */
    storage: {
      status: () => call('orbo.storage', 'status'),
      mount: () => call('orbo.storage', 'mount'),
      eject: (device) => call('orbo.storage', 'eject', { device }),
      folders: (path) => call('orbo.storage', 'folders', { path }),
      // install space (#251)
      space: () => call('orbo.storage', 'space'),
      useDrive: (device, confirm) => call('orbo.storage', 'useDrive', { device, confirm }),
      useFlash: (size) => call('orbo.storage', 'useFlash', { size }),
      stopExtra: () => call('orbo.storage', 'stopExtra'),
      removeVolume: () => call('orbo.storage', 'removeVolume'),
    },

    /* terminal (#202) */
    terminal: {
      open: (o) => call('orbo.terminal', 'open', { tls: o.tls, host: o.host }),
      close: () => call('orbo.terminal', 'close'),
    },

    /* system (#66) */
    maintenance: {
      status: () => call('orbo.system', 'status'),
      sensors: () => call('orbo.system', 'sensors'), // temperature (#365)
      backup: () => call('orbo.system', 'backup', {}, { timeoutMs: 60_000 }),
      uploadStart: (kind, size) => call('orbo.system', 'uploadStart', { kind, size }),
      uploadChunk: (offset, data) => call('orbo.system', 'uploadChunk', { offset, data }),
      uploadCancel: () => call('orbo.system', 'uploadCancel'),
      firmwareCheck: () => call('orbo.system', 'firmwareCheck', {}, { timeoutMs: 60_000 }),
      sysupgrade: (o) => call('orbo.system', 'sysupgrade', { wipe: !o.keep }),
      setSchedule: (s) =>
        call('orbo.system', 'setSchedule', { enabled: s.enabled, day: s.day, time: s.time }),
      setQuick: (quick) => call('orbo.system', 'setQuick', { quick }), // quick toggles (#204)
      restartWifi: () => call('orbo.system', 'restartWifi'),
      factoryReset: () => call('orbo.system', 'factoryReset', { confirm: 'factory-reset' }),
    },

    /* firmware (#252) */
    firmware: {
      status: () => call('orbo.firmware', 'status'),
      check: (version) => call('orbo.firmware', 'check', version ? { version } : {}),
      build: (version) => call('orbo.firmware', 'build', { version }),
      cancel: () => call('orbo.firmware', 'cancel'),
    },

    /* banip (#364) */
    banip: {
      status: () => call('orbo.banip', 'status'),
      setEnabled: (enabled, lists) =>
        call('orbo.banip', 'setEnabled', { enabled, ...(lists ? { lists } : {}) }),
      setLists: (lists) => call('orbo.banip', 'setLists', { lists }),
      addAllow: (address, name) => call('orbo.banip', 'addAllow', { address, ...(name ? { name } : {}) }),
      removeAllow: (address) => call('orbo.banip', 'removeAllow', { address }),
      update: () => call('orbo.banip', 'update'),
    },

    /* apps (#78) */
    apps: {
      status: () => call('orbo.apps', 'status'),
      setEnabled: (enabled) => call('orbo.apps', 'setEnabled', { enabled }),
      reset: () => call('orbo.apps', 'reset'),
    },

    /* tailscale (#209) */
    tailscale: {
      status: () => call('orbo.tailscale', 'status'),
      setEnabled: (enabled) => call('orbo.tailscale', 'setEnabled', { enabled }),
      login: (authKey) => call('orbo.tailscale', 'login', authKey ? { auth_key: authKey } : {}),
      logout: () => call('orbo.tailscale', 'logout'),
      setOptions: (o) => call('orbo.tailscale', 'setOptions', { ...o }),
      setFirewall: (enabled) => call('orbo.tailscale', 'setFirewall', { enabled }),
    },

    /* notifications (#253) */
    notify: {
      get: () => call('orbo.notify', 'get'),
      set: (changes) => call('orbo.notify', 'set', { ...changes }),
      test: (channel) => call('orbo.notify', 'test', { channel }),
      weeklyPreview: () => call('orbo.notify', 'weeklyPreview'),
      weeklySend: (channel) => call('orbo.notify', 'weeklySend', { channel }),
    },

    /* backups (#255) */
    backups: {
      status: () => call('orbo.backup', 'status'),
      configure: (s) =>
        call('orbo.backup', 'configure', {
          schedule: s.schedule,
          day: s.day,
          time: s.time,
          before_apply: s.before_apply,
          usb: s.usb,
          local_max: s.local_max,
          remote: { ...s.remote },
        }),
      take: () => call('orbo.backup', 'take', {}, { timeoutMs: 60_000 }),
      remove: (id) => call('orbo.backup', 'remove', { id }),
      download: (id) => call('orbo.backup', 'download', { id }, { timeoutMs: 30_000 }),
      compare: (id, against) =>
        call('orbo.backup', 'compare', against ? { id, against } : { id }, { timeoutMs: 30_000 }),
      restore: (id) => call('orbo.backup', 'restore', { id }, { timeoutMs: 60_000 }),
    },

    /* mesh (#250) */
    mesh: {
      status: () => call('orbo.mesh', 'status'),
      setHost: (enabled, radio, side) =>
        call('orbo.mesh', 'setHost', {
          enabled,
          ...(radio ? { radio } : {}),
          ...(side === undefined ? {} : { side }),
        }),
      setSatellite: (enabled, code, backhaul) =>
        call('orbo.mesh', 'setSatellite', enabled ? { enabled, code, backhaul } : { enabled }),
    },

    /* wi-fi sync (#354) */
    wifiSync: {
      status: () => call('orbo.wifisync', 'status'),
      addPeer: (name) => call('orbo.wifisync', 'addPeer', { name }),
      removePeer: (id) => call('orbo.wifisync', 'removePeer', { id }),
      join: (code) => call('orbo.wifisync', 'join', { code }),
      leave: () => call('orbo.wifisync', 'leave'),
      syncNow: () => call('orbo.wifisync', 'syncNow'),
      // channel plan (#356)
      plan: () => call('orbo.wifisync', 'plan'),
      planLook: () => call('orbo.wifisync', 'planLook', {}, { timeoutMs: WIFI_SCAN_TIMEOUT_MS }),
      planSend: (id, radios) => call('orbo.wifisync', 'planSend', { id, radios }),
      // access point updates (#394)
      updates: () => call('orbo.wifisync', 'updates'),
      updatesStart: (ids) => call('orbo.wifisync', 'updatesStart', { ids }),
      updatesStop: () => call('orbo.wifisync', 'updatesStop'),
      updatesAllow: (enabled) => call('orbo.wifisync', 'updatesAllow', { enabled }),
    },

    /* device approval (#358) */
    approval: {
      status: () => call('orbo.approval', 'status'),
      setEnabled: (enabled, label) =>
        call('orbo.approval', 'setEnabled', { enabled, ...(label ? { label } : {}) }),
      approve: (mac) => call('orbo.approval', 'approve', { mac }),
      revoke: (mac) => call('orbo.approval', 'revoke', { mac }),
      restart: () => call('orbo.approval', 'restart'),
    },

    /* guest access (#359) */
    guestPass: {
      status: () => call('orbo.guestpass', 'status'),
      start: ({ hours, weekend, end }) =>
        call('orbo.guestpass', 'start', weekend ? { weekend, end } : { hours, end }),
      end: () => call('orbo.guestpass', 'end'),
    },

    /* wi-fi passwords (#392) */
    wifiPass: {
      status: () => call('orbo.wifipass', 'status'),
      add: ({ section, name, to, key }) =>
        call('orbo.wifipass', 'add', { section, name, to, ...(key ? { key } : {}) }),
      show: (id) => call('orbo.wifipass', 'show', { id }),
      revoke: (id) => call('orbo.wifipass', 'revoke', { id }),
    },

    /* wi-fi schedules (#360) */
    wifiSchedule: {
      status: () => call('orbo.wifischedule', 'status'),
      override: (iface, on) => call('orbo.wifischedule', 'override', { iface, on }),
    },

    /* lights (#400) */
    leds: {
      status: () => call('orbo.leds', 'status'),
      set: ({ mode, start, stop }) => call('orbo.leds', 'set', { mode, start, stop }),
      blink: (stop) => call('orbo.leds', 'blink', { stop }),
    },

    /* PoE (#402) */
    poe: {
      status: () => call('orbo.poe', 'status'),
      setPort: (port, enabled, force) => call('orbo.poe', 'setPort', { port, enabled, force }),
      restart: (port, force) => call('orbo.poe', 'restart', { port, force }),
    },

    /* public address (#426) */
    pubip: {
      status: () => call('orbo.pubip', 'status'),
      lookup: (id) => call('orbo.pubip', 'lookup', { interface: id }),
      configure: (auto) => call('orbo.pubip', 'configure', { auto }),
    },

    /* guided connection check (#357) */
    check: {
      status: () => call('orbo.check', 'status'),
      start: () => call('orbo.check', 'start'),
      tool: (kind, host) => call('orbo.check', 'tool', { kind, host }),
    },

    /* accounts (#257) */
    accounts: {
      list: async () => map(await call<{ accounts: Account[] }>('orbo.accounts', 'list'), (d) => d.accounts),
      add: async (a) =>
        map(await call<{ accounts: Account[] }>('orbo.accounts', 'add', { ...a }), (d) => d.accounts),
      update: async (username, changes) =>
        map(
          await call<{ accounts: Account[] }>('orbo.accounts', 'update', { username, ...changes }),
          (d) => d.accounts,
        ),
      remove: async (username) =>
        map(await call<{ accounts: Account[] }>('orbo.accounts', 'remove', { username }), (d) => d.accounts),
    },

    /* two-step sign-in (#395): `time` is only used while no time server has set the router's clock. */
    twostep: {
      challenge: () => call('orbo.twostep', 'challenge'),
      verify: async (code) => empty(await call('orbo.twostep', 'verify', { code, time: unixNow() })),
      status: () => call('orbo.twostep', 'status'),
      start: () => call('orbo.twostep', 'start'),
      confirm: (code) => call('orbo.twostep', 'confirm', { code, time: unixNow() }),
      disable: (code) => call('orbo.twostep', 'disable', { code, time: unixNow() }),
      newCodes: (code) => call('orbo.twostep', 'newCodes', { code, time: unixNow() }),
      reset: async (username) => empty(await call('orbo.twostep', 'reset', { username })),
    },

    /* home assistant (#258) */
    homeassistant: {
      status: () => call('orbo.homeassistant', 'status'),
      configure: (input) => call('orbo.homeassistant', 'configure', { ...input }),
      // A broker that does not answer: mosquitto_pub is stopped after 8 s on the router.
      test: (input) => call('orbo.homeassistant', 'test', { ...input }, { timeoutMs: 20_000 }),
    },

    /* data allowance (#363) */
    allowance: {
      status: () => call('orbo.allowance', 'status'),
      set: (input) => call('orbo.allowance', 'set', { ...input }),
      lift: (uplink, lifted) => call('orbo.allowance', 'lift', { uplink, lifted }),
    },

    /* change history (#399) */
    history: {
      list: (o) => call('orbo.history', 'list', { ...o }),
      undo: (id, label) => call('orbo.history', 'undo', label ? { id, label } : { id }),
    },
  };
}

export const backend: Backend = createRouterBackend();
