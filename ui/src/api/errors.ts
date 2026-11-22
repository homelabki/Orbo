// Every backend method resolves to a Result: no exceptions cross the API boundary.

export type ApiErrorKind =
  | 'session-expired' // the rpcd session is gone (timeout, logout, reboot): show the login screen
  | 'permission-denied' // the session exists but the ACL does not allow the call
  | 'not-found' // object, method or UCI section does not exist (often: optional package missing)
  | 'invalid' // bad arguments or a validation error; `fields` says which
  | 'conflict' // another change set is already being applied
  | 'timeout' // the router did not answer in time
  | 'network' // no HTTP response at all (router rebooting, Wi-Fi changed, cable out)
  | 'unknown';

export interface ApiError {
  kind: ApiErrorKind;
  /** Developer-facing message (shown under "Details"). */
  message: string;
  /** `object.method` that failed, for error banners and bug reports. */
  call?: string;
  /** ubus status code or JSON-RPC error code, when there is one. */
  code?: number;
  /** Validation errors by field path, e.g. { "wifi.0.key": "too-short" }. Values are i18n key suffixes. */
  fields?: Record<string, string>;
}

export type Result<T> = { ok: true; data: T } | { ok: false; error: ApiError };

export const ok = <T>(data: T): Result<T> => ({ ok: true, data });
export const err = (kind: ApiErrorKind, message: string, extra: Partial<ApiError> = {}): Result<never> => ({
  ok: false,
  error: { kind, message, ...extra },
});

/** For code paths where failure is a bug (tests, fixtures). */
export function unwrap<T>(r: Result<T>): T {
  if (!r.ok) throw new Error(`${r.error.call ?? 'call'} failed: ${r.error.kind}: ${r.error.message}`);
  return r.data;
}

export function map<T, U>(r: Result<T>, f: (t: T) => U): Result<U> {
  return r.ok ? ok(f(r.data)) : r;
}

// ubus status codes (libubus `enum ubus_msg_status`).
export const UBUS_STATUS = {
  OK: 0,
  INVALID_COMMAND: 1,
  INVALID_ARGUMENT: 2,
  METHOD_NOT_FOUND: 3,
  NOT_FOUND: 4,
  NO_DATA: 5,
  PERMISSION_DENIED: 6,
  TIMEOUT: 7,
  NOT_SUPPORTED: 8,
  UNKNOWN_ERROR: 9,
  CONNECTION_FAILED: 10,
} as const;

export function kindFromUbusStatus(code: number): ApiErrorKind {
  switch (code) {
    case UBUS_STATUS.INVALID_COMMAND:
    case UBUS_STATUS.INVALID_ARGUMENT:
      return 'invalid';
    case UBUS_STATUS.METHOD_NOT_FOUND:
    case UBUS_STATUS.NOT_FOUND:
    case UBUS_STATUS.NO_DATA:
    case UBUS_STATUS.NOT_SUPPORTED:
      return 'not-found';
    case UBUS_STATUS.PERMISSION_DENIED:
      return 'permission-denied';
    case UBUS_STATUS.TIMEOUT:
      return 'timeout';
    default:
      return 'unknown';
  }
}

// JSON-RPC error codes used by uhttpd-mod-ubus.
export const JSONRPC = {
  PARSE_ERROR: -32700,
  INVALID_REQUEST: -32600,
  METHOD_NOT_FOUND: -32601,
  INVALID_PARAMS: -32602,
  INTERNAL_ERROR: -32603,
  OBJECT_NOT_FOUND: -32000,
  SESSION_NOT_FOUND: -32001,
  ACCESS_DENIED: -32002,
  TIMEOUT: -32003,
} as const;

export function kindFromJsonRpc(code: number, hadSession: boolean): ApiErrorKind {
  switch (code) {
    case JSONRPC.ACCESS_DENIED:
    case JSONRPC.SESSION_NOT_FOUND:
      // rpcd answers "Access denied" both for expired sessions and for ACL misses on unknown sessions.
      return hadSession ? 'session-expired' : 'permission-denied';
    case JSONRPC.OBJECT_NOT_FOUND:
    case JSONRPC.METHOD_NOT_FOUND:
      return 'not-found';
    case JSONRPC.INVALID_PARAMS:
      return 'invalid';
    case JSONRPC.TIMEOUT:
      return 'timeout';
    default:
      return 'unknown';
  }
}
