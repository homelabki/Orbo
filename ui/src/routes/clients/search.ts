// Search entries for the Clients screen: every device the router knows (see src/lib/search/registry.ts).
import { backend } from '$api';
import { setting } from '$lib/search/content';
import type { SearchEntry, SearchModule } from '$lib/search/registry';

// device approval (#358)
export const entries: SearchModule['entries'] = () => [
  setting('clients', 'approval', { title: 'approval.title', keywords: 'search.kw.approval' }),
];

export const provider: SearchModule['provider'] = async () => {
  const r = await backend.clients.list();
  if (!r.ok) return [];
  return r.data.map((c): SearchEntry => ({
    id: `client.${c.mac}`,
    group: 'clients',
    title: c.name,
    subtitle: [c.ipv4, c.mac, c.vendor].filter(Boolean).join(' · '),
    icon: 'clients',
    route: `/clients/${c.mac}`,
  }));
};
