# demo

The public demo site (#74), published to GitHub Pages by `.github/workflows/pages.yml`:

| Path | What |
| --- | --- |
| `/` | Landing page: `site/index.html` (pitch, screenshots, install command, links to the demo and the source) |
| `/demo/` | The real UI (`ui/`) built on the in-browser mock backend (`npm run build:demo`), with the "Demo, no real router" banner, "Restart demo", "Try safe apply", and links to the install section and the source code |
| `/feed/` | The apk feed, published by `release.yml` (left alone by `pages.yml`) |

Everything is static and self-contained: no script on the landing page, no web font, no CDN, nothing fetched from another host. Demo changes live in the browser tab's `sessionStorage` only.

Build it locally:

```sh
(cd ui && npm ci && npm run build:demo)
scripts/build-site.sh ui/dist-demo demo build/site   # copies docs/assets (logo, screenshots), runs scripts/check-site.sh
npx --prefix ui vite preview --outDir ../build/site  # or any static server, then open http://localhost:4173/
```

(`pages.yml` builds the demo with `--base=/Orbo/demo/` for `https://homelabki.github.io/Orbo/`.)

`scripts/check-site.sh` fails when the landing page references a missing file or when any HTML, CSS or JS file loads something from another host. CI assembles and checks the site on every PR (UI job); only `pages.yml` deploys it.

## Going live (maintainer)

Publishing is skipped while the repository is private (`if: github.event.repository.private == false`). After making it public:

1. Settings › Pages: deploy from the `gh-pages` branch, `/` (root).
2. Actions › Demo site › Run workflow (or push to `main`). The site appears at `https://homelabki.github.io/Orbo/`, the demo at `/Orbo/demo/`.
3. Regenerate the screenshots first if the UI changed (`docs/screenshots.md`): the landing page uses `docs/assets/screenshots/`.
