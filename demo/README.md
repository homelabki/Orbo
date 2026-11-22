# demo

The public demo is the real UI (`ui/`) built with the mock backend (`npm run build:demo`) and published at `/demo/` on GitHub Pages, with a "Demo, no real router" banner and a "Restart demo" button. Changes persist in the browser session only.

`site/` will hold the small landing page served at `/`: one-line pitch, screenshots, install command and a link to the demo.

Publishing is disabled while the repository is private (see `docs/ci.md`).
