// JSON-RPC 2.0 transport to uhttpd-mod-ubus (`/ubus`, ubus_prefix of the "orbo" uhttpd instance).
import {
  err,
  kindFromJsonRpc,
  kindFromUbusStatus,
  ok,
  UBUS_STATUS,
  type ApiError,
  type ApiErrorKind,
  type Result,
} from './errors';

export const NULL_SESSION = '00000000000000000000000000000000';

export interface RpcOptions {
  /** Endpoint, default `/ubus` (same origin). */
  url?: string;
  /** Per-call timeout in ms, default 20 s. */
  timeoutMs?: number;
  fetch?: typeof fetch;
}

type JsonRpcResponse =
  | { jsonrpc: '2.0'; id: number; result: [number, unknown?] }
  | { jsonrpc: '2.0'; id: number; error: { code: number; message: string } };

const KINDS: readonly ApiErrorKind[] = [
  'session-expired',
  'permission-denied',
  'not-found',
  'invalid',
  'conflict',
  'timeout',
  'network',
  'unknown',
];

function pluginError(data: unknown): (Pick<ApiError, 'message' | 'fields'> & { kind?: ApiErrorKind }) | null {
  const e = (data as { error?: unknown } | undefined)?.error as Partial<ApiError> | undefined;
  if (!e || typeof e !== 'object' || typeof e.message !== 'string') return null;
  const fields =
    e.fields && typeof e.fields === 'object' && !Array.isArray(e.fields)
      ? (e.fields as Record<string, string>)
      : undefined;
  // session-expired and network are decided by the transport, never by a plugin body.
  const kind =
    KINDS.includes(e.kind as ApiErrorKind) && e.kind !== 'session-expired' && e.kind !== 'network'
      ? e.kind
      : undefined;
  return { kind, message: e.message, fields };
}

export class Rpc {
  session = NULL_SESSION;
  private id = 0;
  private readonly url: string;
  private readonly timeoutMs: number;
  private readonly fetchImpl: typeof fetch;
  /** Called once per expiry so the app can show the login screen. */
  onSessionExpired: (() => void) | undefined;

  constructor(opts: RpcOptions = {}) {
    this.url = opts.url ?? '/ubus';
    this.timeoutMs = opts.timeoutMs ?? 20_000;
    this.fetchImpl = opts.fetch ?? ((...a) => fetch(...a));
  }

  async call<T>(
    object: string,
    method: string,
    args: object = {},
    /** `session`: call with this rpcd session instead (reconnect token, #237: the null session). */
    opts: { timeoutMs?: number; session?: string } = {},
  ): Promise<Result<T>> {
    const call = `${object}.${method}`;
    const sid = opts.session ?? this.session;
    const hadSession = sid !== NULL_SESSION;
    const body = JSON.stringify({
      jsonrpc: '2.0',
      id: ++this.id,
      method: 'call',
      params: [sid, object, method, args],
    });
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), opts.timeoutMs ?? this.timeoutMs);
    let res: Response;
    try {
      res = await this.fetchImpl(this.url, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body,
        signal: ctrl.signal,
        credentials: 'same-origin',
        cache: 'no-store',
      });
    } catch (e) {
      const aborted = e instanceof DOMException && e.name === 'AbortError';
      return err(aborted ? 'timeout' : 'network', aborted ? 'Request timed out' : String(e), { call });
    } finally {
      clearTimeout(timer);
    }

    let json: JsonRpcResponse;
    try {
      json = (await res.json()) as JsonRpcResponse;
    } catch {
      return err('unknown', `HTTP ${res.status}: not a JSON-RPC response`, { call, code: res.status });
    }

    if ('error' in json) {
      const kind = kindFromJsonRpc(json.error.code, hadSession);
      if (kind === 'session-expired') this.expire();
      return err(kind, json.error.message, { call, code: json.error.code });
    }

    const [status, data] = json.result;
    if (status !== 0) {
      // Orbo plugins answer errors with a body: { error: { kind, message, fields? } } (docs/api.md).
      const body = pluginError(data);
      if (body)
        return err(body.kind ?? kindFromUbusStatus(status), body.message, {
          call,
          code: status,
          ...(body.fields ? { fields: body.fields } : {}),
        });
      // #310: no body. For status 2 that is usually rpcd itself refusing an argument the plugin
      // method does not declare (it checks them against the method's signature first).
      const why =
        status === UBUS_STATUS.INVALID_ARGUMENT
          ? ' (invalid argument, no details: rpcd refuses arguments the method does not declare)'
          : '';
      return err(kindFromUbusStatus(status), `ubus status ${status}${why}`, { call, code: status });
    }
    return ok((data ?? {}) as T);
  }

  private expire() {
    this.session = NULL_SESSION;
    this.onSessionExpired?.();
  }
}
