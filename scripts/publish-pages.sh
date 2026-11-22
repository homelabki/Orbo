#!/bin/sh
# Replace the site on the gh-pages branch with <site-dir>, keeping /feed (owned by the release workflow).
#   publish-pages.sh <site-dir>
set -eu
site=$(cd "$1" && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
remote=$(git remote get-url origin)

if git ls-remote --exit-code --heads origin gh-pages >/dev/null 2>&1; then
  git clone --quiet --depth 1 --branch gh-pages "$remote" "$work"
else
  git init --quiet "$work" && git -C "$work" checkout --quiet -b gh-pages && git -C "$work" remote add origin "$remote"
fi

find "$work" -mindepth 1 -maxdepth 1 ! -name .git ! -name feed -exec rm -rf {} +
cp -R "$site/." "$work/"
cd "$work"
git config user.name "orbo-pages-bot"
git config user.email "orbo-pages-bot@users.noreply.github.com"
git add -A
git commit --quiet -m "chore(demo): deploy site" || { echo "No changes"; exit 0; }
git push --quiet origin gh-pages
