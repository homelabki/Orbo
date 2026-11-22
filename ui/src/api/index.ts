// Public API for screens: `import { backend, type ApplyStatus } from '$api'`.
// `$backend` is the router client or the mock, chosen at build time (vite.config.ts).
export { backend } from '$backend';
export type { Backend, R } from './contract';
export * from './errors';
export type * from './types';
export { isDemo, resetDemo } from './demo';
