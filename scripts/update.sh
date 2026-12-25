#!/usr/bin/env bash
# Add (or refresh) the manifest directory for a release of one upstream tool.
#
#   scripts/update.sh <tool> [<tag>]
#
#   tool   rossi | eventb-checker | eventb-animate | rodin   (the `tool` names
#          eventb-rossi/release-automation sends), or `all`
#   tag    release tag, e.g. v0.3.0; default: the latest stable release
#
# The new version directory is a copy of the newest existing one with the
# version, release date, release-notes link, installer URLs and hashes
# replaced. URLs and hashes come from the GitHub release itself, so nothing is
# downloaded unless GitHub has no digest for an asset.
#
# Exit status: 0 done or nothing to do, 3 the release has no Windows assets
# yet (retry later), anything else is an error.
set -euo pipefail

ORG=eventb-rossi
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

usage() {
  sed -n '2,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2
  exit 2
}

# Regex of the release asset that installs on <arch>, per tool.
asset_pattern() {
  case "$1:$2" in
    rossi:x64)            echo '^rossi-x86_64-pc-windows-msvc\.zip$' ;;
    rossi:arm64)          echo '^rossi-aarch64-pc-windows-msvc\.zip$' ;;
    eventb-checker:x64)   echo '^eventb-checker-.+-windows-x64\.zip$' ;;
    eventb-checker:arm64) echo '^eventb-checker-.+-windows-arm64\.zip$' ;;
    eventb-animate:x64)   echo '^eventb-animate-win-x64\.zip$' ;;
    rodin:x64)            echo '^rodin-.+-rossi-win32\.win32\.x86_64\.zip$' ;;
    *) return 1 ;;
  esac
}

# A bare `1.14` is a float to YAML and would lose a trailing zero (1.10 -> 1.1).
yaml_version() {
  if [[ $1 =~ ^[0-9]+(\.[0-9]+)?$ ]]; then printf "'%s'" "$1"; else printf '%s' "$1"; fi
}

update_one() {
  local tool=$1 tag=${2:-} repo name
  case "$tool" in
    rossi)          repo=rossi          name=Rossi ;;
    eventb-checker) repo=eventb-checker name=EventBChecker ;;
    eventb-animate) repo=eventb-animate name=EventBAnimate ;;
    rodin)          repo=Rodin-Bundle   name=RodinBundle ;;
    *) echo "unknown tool: $tool" >&2; usage ;;
  esac
  local id="Rossi.$name" dir="$ROOT/manifests/r/Rossi/$name"

  local release
  if [ -n "$tag" ]; then
    release=$(gh api "repos/$ORG/$repo/releases/tags/$tag")
  else
    release=$(gh api "repos/$ORG/$repo/releases/latest")
    tag=$(jq -r .tag_name <<<"$release")
  fi
  if [ "$(jq -r '.prerelease or .draft' <<<"$release")" = true ]; then
    echo "$id: $tag is a pre-release, skipped"
    return 0
  fi

  # Rodin-Bundle tags read v3.10.0-2611; winget sorts `3.10.0-2611` below a
  # plain `3.10.0`, so the build number becomes a fourth version field.
  local version=${tag#v}
  [ "$tool" = rodin ] && version=${version//-/.}
  local date
  date=$(jq -r '.published_at[0:10]' <<<"$release")

  local template
  template=$(find "$dir" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | tail -n 1)
  [ -n "$template" ] || { echo "$id: no existing version to copy from in $dir" >&2; return 1; }

  # One "<arch> <url> <SHA256>" line per architecture the template installs.
  local arch pattern asset url digest assets=''
  while read -r arch; do
    pattern=$(asset_pattern "$tool" "$arch") ||
      { echo "$id: no asset pattern for architecture $arch" >&2; return 1; }
    asset=$(jq -c --arg re "$pattern" '[.assets[] | select(.name | test($re))]' <<<"$release")
    case $(jq length <<<"$asset") in
      1) ;;
      0) echo "$id: $tag has no asset matching $pattern yet" >&2; return 3 ;;
      *) echo "$id: $tag has several assets matching $pattern" >&2; return 1 ;;
    esac
    url=$(jq -r '.[0].browser_download_url' <<<"$asset")
    digest=$(jq -r '.[0].digest // ""' <<<"$asset")
    if [[ $digest == sha256:* ]]; then
      digest=${digest#sha256:}
    else
      echo "$id: GitHub has no digest for ${url##*/}, downloading it" >&2
      digest=$(curl -fsSL "$url" | sha256sum | cut -d' ' -f1)
    fi
    assets+="$arch $url ${digest^^}"$'\n'
  done < <(sed -n 's/^- Architecture: //p' "$dir/$template/$id.installer.yaml")

  local out="$dir/$version" tmp="$TMP/$name" file
  mkdir -p "$tmp"
  for file in "$id.yaml" "$id.installer.yaml" "$id.locale.en-US.yaml"; do
    ASSETS=$assets awk \
      -v version="$(yaml_version "$version")" -v date="$date" \
      -v notes="https://github.com/$ORG/$repo/releases/tag/$tag" '
      BEGIN {
        n = split(ENVIRON["ASSETS"], lines, "\n")
        for (i = 1; i <= n; i++)
          if (split(lines[i], f, " ") == 3) { url[f[1]] = f[2]; sha[f[1]] = f[3] }
      }
      /^PackageVersion:/          { print "PackageVersion: " version; next }
      /^ReleaseDate:/             { print "ReleaseDate: " date; next }
      /^ReleaseNotesUrl:/         { print "ReleaseNotesUrl: " notes; next }
      /^- Architecture:/          { arch = $3 }
      /^  InstallerUrl:/          { print "  InstallerUrl: " url[arch]; next }
      /^  InstallerSha256:/       { print "  InstallerSha256: " sha[arch]; next }
      { print }
    ' "$dir/$template/$file" >"$tmp/$file"
  done

  if [ -d "$out" ] && diff -rq "$tmp" "$out" >/dev/null; then
    echo "$id: $version is up to date"
    return 0
  fi
  mkdir -p "$out"
  cp "$tmp"/* "$out/"
  echo "$id: wrote $version (from $template)"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    echo "changed=true" >>"$GITHUB_OUTPUT"
  fi
}

[ $# -ge 1 ] && [ $# -le 2 ] || usage
if [ "$1" = all ]; then
  [ $# -eq 1 ] || usage
  # Each tool runs in its own subshell, outside any `||`, so that `set -e`
  # still applies inside it and one failing tool does not stop the others.
  status=0
  for tool in rossi eventb-checker eventb-animate rodin; do
    set +e
    (set -e; update_one "$tool")
    rc=$?
    set -e
    [ "$rc" -le "$status" ] || status=$rc
  done
  exit "$status"
fi
update_one "$@"
