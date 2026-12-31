// two-step sign-in (#395): the demo's `orbo.twostep`, following router/ucode/orbo-twostep.uc. The demo has
// no secret to protect: it takes any 6 digits as the app's code, except 000000 and the last one used, so
// both the right and the wrong path can be tried without a phone.
import { err, ok, type Result } from '../api/errors';
import type { Backend, R } from '../api/contract';
import type { TwoStepStatus } from '../api/types';

export interface MockTwoStep {
  users: Record<string, { since: number; last: string; codes: string[]; tries: number; until: number }>;
}

export const WRONG_CODE = '000000';
const SECRET = 'ORBODEMOJBSWY3DPEHPK3PXPJBSWY3DP';
const FREE_TRIES = 5;

type Call = <T>(name: string, fn: (t: number) => Result<T>) => R<T>;

const recovery = (seed: number): string[] =>
  Array.from({ length: 10 }, (_, i) => {
    const s = ((seed + 1) * 7_919_317 + i * 104_729_113).toString(32).replace(/[ilou]/g, 'x');
    const c = (s + '7k3m9p2q4r').slice(0, 10);
    return `${c.slice(0, 5)}-${c.slice(5)}`;
  });

export function mockTwoStep(
  call: Call,
  db: () => MockTwoStep,
  session: () => { username: string; code?: boolean } | null,
): Backend['twostep'] {
  const me = () => session()?.username ?? 'root';
  const refuse = (name: string, code: string, extra: Record<string, string> = {}) =>
    err('invalid', 'the code was not accepted', { call: name, code: 2, fields: { code, ...extra } });
  const off = (name: string) =>
    err('conflict', 'two-step sign-in is off for this account', { call: name, code: 9 });
  const view = (): TwoStepStatus => {
    const u = db().users[me()];
    return {
      username: me(),
      on: !!u,
      since: u?.since ?? 0,
      codes_left: u?.codes.length ?? 0,
      clock: true,
      available: true,
    };
  };

  /** Uses up `typed` for the signed-in account; the error, or null when it was right. */
  function use(name: string, typed: string, t: number): Result<never> | null {
    const u = db().users[me()];
    if (!u) return off(name);
    const code = typed.replace(/[\s-]/g, '').toLowerCase();
    if (!code) return refuse(name, 'required');
    if (code.length === 10) {
      const i = u.codes.findIndex((c) => c.replace('-', '') === code);
      if (i < 0) return refuse(name, 'bad-code');
      u.codes.splice(i, 1);
      u.tries = u.until = 0;
      return null;
    }
    if (!/^\d{6}$/.test(code)) return refuse(name, 'bad-value');
    if (t < u.until) return refuse(name, 'wait', { wait: String(Math.ceil((u.until - t) / 1000)) });
    if (code === u.last) return refuse(name, 'used');
    if (code === WRONG_CODE) {
      const wait = ++u.tries < FREE_TRIES ? 0 : Math.min(30 * 2 ** (u.tries - FREE_TRIES), 900);
      u.until = t + wait * 1000;
      return refuse(name, 'bad-code', wait ? { wait: String(wait) } : {});
    }
    u.last = code;
    u.tries = u.until = 0;
    return null;
  }

  return {
    challenge: () =>
      call('orbo.twostep.challenge', (t) =>
        ok({
          username: me(),
          required: !!session()?.code,
          clock: true,
          wait: Math.max(0, Math.ceil(((db().users[me()]?.until ?? 0) - t) / 1000)),
        }),
      ),
    verify: (code) =>
      call<void>('orbo.twostep.verify', (t) => {
        const bad = use('orbo.twostep.verify', code, t);
        if (bad) return bad;
        delete session()!.code;
        return ok(undefined);
      }),
    status: () => call('orbo.twostep.status', () => ok(view())),
    start: () =>
      call('orbo.twostep.start', () =>
        ok({
          secret: SECRET,
          uri: `otpauth://totp/Orbo%20demo:${encodeURIComponent(me())}?secret=${SECRET}&issuer=Orbo%20demo&algorithm=SHA1&digits=6&period=30`,
        }),
      ),
    confirm: (code) =>
      call('orbo.twostep.confirm', (t) => {
        const typed = code.replace(/\s/g, '');
        if (!typed) return refuse('orbo.twostep.confirm', 'required');
        if (!/^\d{6}$/.test(typed)) return refuse('orbo.twostep.confirm', 'bad-value');
        if (typed === WRONG_CODE) return refuse('orbo.twostep.confirm', 'bad-code');
        const codes = recovery(Math.floor(t / 1000));
        db().users[me()] = {
          since: Math.floor(t / 1000),
          last: typed,
          codes: [...codes],
          tries: 0,
          until: 0,
        };
        return ok({ codes, status: view() });
      }),
    disable: (code) =>
      call('orbo.twostep.disable', (t) => {
        const bad = use('orbo.twostep.disable', code, t);
        if (bad) return bad;
        delete db().users[me()];
        return ok(view());
      }),
    newCodes: (code) =>
      call('orbo.twostep.newCodes', (t) => {
        const bad = use('orbo.twostep.newCodes', code, t);
        if (bad) return bad;
        const codes = recovery(Math.floor(t / 1000) + 1);
        db().users[me()]!.codes = [...codes];
        return ok({ codes, status: view() });
      }),
    reset: (username) =>
      call<void>('orbo.twostep.reset', () => {
        if (username === me())
          return err('invalid', 'use disable for your own account', {
            call: 'orbo.twostep.reset',
            code: 2,
            fields: { username: 'not-allowed' },
          });
        if (!db().users[username]) return off('orbo.twostep.reset');
        delete db().users[username];
        return ok(undefined);
      }),
  };
}
