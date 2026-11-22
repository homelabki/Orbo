#!/bin/sh
# Copyright 2026 The Orbo authors
# SPDX-License-Identifier: Apache-2.0
#
# Prepares a release commit on the current branch (see docs/ci.md#releases):
#   release-prepare.sh <X.Y.Z>
#
# - sets PKG_VERSION (and PKG_RELEASE:=1) in package/orbo/Makefile
# - prepends a CHANGELOG.md section built from the Conventional Commits since
#   the previous v* tag (Features, Fixes, Other; chore(release) commits skipped)
# - commits "chore(release): X.Y.Z"
#
# Run it on a fresh branch chore/release-X.Y.Z from an up-to-date main. It
# creates no tag and pushes nothing. POSIX sh, BSD and GNU userlands.
set -eu

[ $# -eq 1 ] || { echo "usage: $0 <X.Y.Z>" >&2; exit 2; }
version=$1
die() { echo "release-prepare: $*" >&2; exit 1; }

echo "$version" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' ||
  die "version must be X.Y.Z (no leading v): $version"

root=$(git rev-parse --show-toplevel) || die "not in a git repository"
cd "$root"
makefile=package/orbo/Makefile
changelog=CHANGELOG.md

branch=$(git symbolic-ref --quiet --short HEAD) || die "detached HEAD: check out chore/release-$version first"
[ "$branch" != main ] || die "on main: run 'git switch -c chore/release-$version origin/main' first"
[ -z "$(git status --porcelain --untracked-files=no)" ] || die "working tree has uncommitted changes"
! git rev-parse --quiet --verify "refs/tags/v$version" >/dev/null || die "tag v$version already exists"
grep -q '^PKG_VERSION:=' "$makefile" || die "no PKG_VERSION line in $makefile"
if [ -f "$changelog" ] && grep -Eq "^## \\[?$(echo "$version" | sed 's/\./\\./g')\\]?( |\$)" "$changelog"; then
  die "$changelog already has a section for $version"
fi

prev=$(git describe --tags --abbrev=0 --match 'v[0-9]*' HEAD 2>/dev/null || true)
if [ -n "$prev" ]; then range="$prev..HEAD"; else range=HEAD; fi

# owner/repo for PR links, from origin (https or ssh), default homelabki/Orbo.
slug=$(git remote get-url origin 2>/dev/null |
  sed -nE 's#^(https://|ssh://)?([^@/]*@)?github\.com[:/]([^/]+/[^/]+)$#\3#p' | sed 's/\.git$//')
[ -n "$slug" ] || slug=homelabki/Orbo

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
: > "$tmp/feat"; : > "$tmp/fix"; : > "$tmp/other"

for sha in $(git rev-list --no-merges --reverse "$range"); do
  subject=$(git log -1 --format=%s "$sha")
  body=$(git log -1 --format=%b "$sha")
  case $subject in 'chore(release)'*) continue ;; esac

  # type(scope)!: description
  type=$(printf '%s\n' "$subject" | sed -nE 's/^([A-Za-z]+)(\([^)]*\))?!?: .*/\1/p' | tr '[:upper:]' '[:lower:]')
  scope=$(printf '%s\n' "$subject" | sed -nE 's/^[A-Za-z]+\(([^)]*)\)!?: .*/\1/p')
  if [ -n "$type" ]; then
    desc=$(printf '%s\n' "$subject" | sed -E 's/^[A-Za-z]+(\([^)]*\))?!?: //')
  else
    desc=$subject
  fi
  breaking=
  if printf '%s\n' "$subject" | grep -Eq '^[A-Za-z]+(\([^)]*\))?!: ' ||
     printf '%s\n' "$body" | grep -Eq '^BREAKING[ -]CHANGE:'; then
    breaking="**BREAKING:** "
  fi
  # "(#12)" -> "([#12](https://github.com/owner/repo/pull/12))"
  desc=$(printf '%s\n' "$desc" | sed -E "s#\\(\\#([0-9]+)\\)#([\\#\\1](https://github.com/$slug/pull/\\1))#g")
  line="- $breaking${scope:+**$scope:** }$desc"

  case $type in
    feat) printf '%s\n' "$line" >> "$tmp/feat" ;;
    fix) printf '%s\n' "$line" >> "$tmp/fix" ;;
    *) printf '%s\n' "$line" >> "$tmp/other" ;;
  esac
done

# Newest first inside each group, like git log.
group() { # <title> <file>
  [ -s "$2" ] || return 0
  printf '### %s\n\n' "$1"
  awk '{ l[NR] = $0 } END { for (i = NR; i > 0; i--) print l[i] }' "$2"
  printf '\n'
}

{
  printf '## %s (%s)\n\n' "$version" "$(date -u +%Y-%m-%d)"
  if [ -n "$prev" ]; then
    printf '[Compare %s...v%s](https://github.com/%s/compare/%s...v%s)\n\n' "$prev" "$version" "$slug" "$prev" "$version"
  fi
  group Features "$tmp/feat"
  group Fixes "$tmp/fix"
  group Other "$tmp/other"
  [ -s "$tmp/feat" ] || [ -s "$tmp/fix" ] || [ -s "$tmp/other" ] || printf 'No changes.\n\n'
} > "$tmp/section"

# Insert the section before the first "## " heading, keeping any preamble.
if [ -f "$changelog" ]; then
  awk -v sec="$tmp/section" '
    !done && /^## / { while ((getline l < sec) > 0) print l; done = 1 }
    { print }
    END { if (!done) { if (NR) print ""; while ((getline l < sec) > 0) print l } }
  ' "$changelog" > "$tmp/changelog"
else
  { printf '# Changelog\n\n'; cat "$tmp/section"; } > "$tmp/changelog"
fi
# Drop the trailing blank line left by the last group.
awk '{ l[NR] = $0 } END { n = NR; while (n > 0 && l[n] == "") n--; for (i = 1; i <= n; i++) print l[i] }' \
  "$tmp/changelog" > "$changelog"

sed -e "s/^PKG_VERSION:=.*/PKG_VERSION:=$version/" -e 's/^PKG_RELEASE:=.*/PKG_RELEASE:=1/' \
  "$makefile" > "$tmp/Makefile"
cat "$tmp/Makefile" > "$makefile"

git add "$makefile" "$changelog"
git commit --quiet -m "chore(release): $version"

echo "Committed chore(release): $version on $branch (changes since ${prev:-the first commit})."
echo "Next: review $changelog, push, open the PR, merge it, then tag the merge commit:"
echo "  git fetch origin && git tag -a v$version -m v$version <merge-sha> && git push origin v$version"
