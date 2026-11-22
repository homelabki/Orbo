# ui

The Orbo web app: Svelte 5, TypeScript, Vite, Tailwind CSS (purged), no other runtime framework.

Planned layout (built in milestone v0.1):

```
ui/
  src/api/        typed client for every ubus call and ucode plugin method
  src/mock/       mock backend + fixtures (powers the demo site and e2e tests)
  src/i18n/       en.json (v1), fr.json (v2)
  src/lib/        design tokens, components (from the Orbo design system), search index
  src/routes/     screens
  e2e/            Playwright tests
```

Budget: the whole UI must stay under 300 KB gzipped (enforced in CI).
