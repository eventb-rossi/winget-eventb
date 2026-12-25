#!/usr/bin/env bash
# Open a pull request against microsoft/winget-pkgs for the newest version of
# every package that is neither there yet nor already waiting in an open
# pull request.
#
#   scripts/submit.sh            submit
#   DRY_RUN=1 scripts/submit.sh  only print what komac would send
#
# Needs komac and gh on PATH and GITHUB_TOKEN set to a classic token with the
# public_repo scope, whose account has a fork named winget-pkgs.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
UPSTREAM=microsoft/winget-pkgs
export GH_TOKEN=${GH_TOKEN:-${GITHUB_TOKEN:?GITHUB_TOKEN is not set}}

for package in manifests/r/Rossi/*/; do
  package=${package%/}
  id="Rossi.${package##*/}"
  version=$(find "$package" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | tail -n 1)
  dir="$package/$version"

  if gh api "repos/$UPSTREAM/contents/$dir" --silent 2>/dev/null; then
    echo "$id $version: already in $UPSTREAM"
    continue
  fi
  open=$(gh pr list --repo "$UPSTREAM" --state open --search "\"$id\" \"$version\" in:title" \
    --json number --jq 'map(.number) | join(", ")')
  if [ -n "$open" ]; then
    echo "$id $version: waiting in $UPSTREAM pull request $open"
    continue
  fi

  echo "$id $version: submitting"
  komac submit --yes "$dir"
done
