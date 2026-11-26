// Packages (#67): the page on the mock backend — summary, features, the lists, a removal confirmed
// and followed as a job.
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { backend, resetDemo } from '../../mock/backend';

beforeEach(async () => {
  resetDemo();
  await backend.session.login('root', 'demo');
});
afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

describe('Packages page', () => {
  it('shows the summary, features and installed packages', async () => {
    const { default: Page } = await import('./Page.svelte');
    render(Page);
    expect(await screen.findByRole('heading', { name: /packages installed, 3 updates ready/ })).toBeTruthy();
    expect(await screen.findByText('Orbo features')).toBeTruthy();
    expect(await screen.findByText('htop')).toBeTruthy();
    expect(screen.getAllByText('In use').length).toBe(1);
  });

  it('asks before removing, then runs the job', async () => {
    const { default: Page } = await import('./Page.svelte');
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: 'Remove htop' }));
    await fireEvent.click(await screen.findByRole('button', { name: 'Remove' }));
    await waitFor(() => expect(screen.getByText('Removing htop')).toBeTruthy());
  });
});
