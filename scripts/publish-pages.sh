#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Publish to the gh-pages branch of origin.
#   publish-pages.sh <site-dir>          replace the site, keep /feed (pages.yml)
#   publish-pages.sh --feed <feed-dir>   replace /feed only, keep the site (release.yml)
#
# Runs inside an actions/checkout working copy (it reuses its credentials) or
# any clone with push access. pages.yml and release.yml can push at the same
# time, so a rejected push is retried on a fresh clone.
set -eu

mode=site
[ "${1:-}" = "--feed" ] && { mode=feed; shift; }
[ $# -eq 1 ] || { echo "usage: $0 <site-dir> | --feed <feed-dir>" >&2; exit 2; }
src=$(cd "$1" && pwd)
message=${PAGES_COMMIT_MESSAGE:-"chore(demo): deploy site"}
[ "$mode" = feed ] && message=${PAGES_COMMIT_MESSAGE:-"chore(release): update apk feed"}

remote=$(git remote get-url origin)
# actions/checkout keeps the token in the working copy's config, not globally.
auth=$(git config --get-all http.https://github.com/.extraheader 2>/dev/null | tail -n 1 || true)
g() {
  if [ -n "$auth" ]; then git -c "http.https://github.com/.extraheader=$auth" "$@"; else git "$@"; fi
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' INT TERM

# `set -e` does not apply inside a tested function, so every step checks itself.
attempt() {
  rm -rf "$work/pages"
  # Talk to the remote from outside the checkout: actions/checkout v7 keeps its token in a config
  # file the working copy includes, so inside it `g` would send the Authorization header twice and
  # GitHub would refuse the request.
  cd "$work" || return 1
  # Exit code 2 means the branch does not exist yet; anything else is an error, not an empty site.
  rc=0
  g ls-remote --exit-code --heads "$remote" gh-pages >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then
    g clone --quiet --depth 1 --branch gh-pages "$remote" "$work/pages" || return 1
  elif [ "$rc" -eq 2 ]; then
    git init --quiet "$work/pages" || return 1
    git -C "$work/pages" checkout --quiet -b gh-pages || return 1
  else
    echo "gh-pages: cannot reach $remote (git ls-remote exit $rc)" >&2
    return 1
  fi
  cd "$work/pages" || return 1
  if [ "$mode" = feed ]; then
    rm -rf feed && mkdir feed && cp -R "$src/." feed/ || return 1
  else
    find . -mindepth 1 -maxdepth 1 ! -name .git ! -name feed -exec rm -rf {} + || return 1
    cp -R "$src/." . || return 1
  fi
  # Serve files as they are (no Jekyll processing).
  [ -f .nojekyll ] || : > .nojekyll
  git config user.name "orbo-pages-bot" &&
    git config user.email "orbo-pages-bot@users.noreply.github.com" &&
    git add -A || return 1
  if git diff --cached --quiet; then
    echo "gh-pages: no changes"
    return 0
  fi
  git commit --quiet -m "$message" || return 1
  g push --quiet "$remote" HEAD:gh-pages
}

for try in 1 2 3; do
  if (attempt); then exit 0; fi
  echo "gh-pages: publish failed (attempt $try), retrying on a fresh clone" >&2
  sleep $((try * 5))
done
echo "::error::could not publish to gh-pages" >&2
exit 1
