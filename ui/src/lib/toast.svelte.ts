// Toast queue: `toast({ title })` shows a confirmation in <ToastRegion /> for 5 seconds.
export interface ToastItem {
  id: number;
  title: string;
  body?: string;
  tone?: 'success' | 'info' | 'warning' | 'danger';
}

export const toasts: ToastItem[] = $state([]);

let next = 0;
const MAX = 3;

export function toast(item: Omit<ToastItem, 'id'>, timeout = 5000): number {
  const id = ++next;
  toasts.push({ id, ...item });
  if (toasts.length > MAX) toasts.splice(0, toasts.length - MAX);
  if (timeout > 0) setTimeout(() => dismissToast(id), timeout);
  return id;
}

export function dismissToast(id: number): void {
  const i = toasts.findIndex((t) => t.id === id);
  if (i >= 0) toasts.splice(i, 1);
}
