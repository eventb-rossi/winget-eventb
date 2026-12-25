#!/usr/bin/env bash
# Check every manifest against the winget JSON schemas and against the
# directory it sits in. Needs check-jsonschema, or pipx or uvx to fetch it.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
SCHEMAS=https://raw.githubusercontent.com/microsoft/winget-cli/master/schemas/JSON/manifests

if command -v check-jsonschema >/dev/null; then
  check=(check-jsonschema)
elif command -v pipx >/dev/null; then
  check=(pipx run check-jsonschema)
elif command -v uvx >/dev/null; then
  check=(uvx check-jsonschema)
else
  echo "check-jsonschema, pipx or uvx is required" >&2
  exit 1
fi

status=0
fail() {
  echo "::error::$*"
  status=1
}

field() { sed -n "s/^$1: *//p" "$2" | tr -d "'\"" | head -n 1; }

for dir in manifests/r/Rossi/*/*/; do
  dir=${dir%/}
  version=${dir##*/}
  name=${dir%/*}
  id="Rossi.${name##*/}"

  expected=$(printf '%s\n' "$id.installer.yaml" "$id.locale.en-US.yaml" "$id.yaml")
  [ "$(find "$dir" -mindepth 1 -printf '%f\n' | LC_ALL=C sort)" = "$expected" ] ||
    fail "$dir: expected exactly $id.yaml, $id.installer.yaml and $id.locale.en-US.yaml"

  for file in "$dir"/*.yaml; do
    [ "$(field PackageIdentifier "$file")" = "$id" ] || fail "$file: PackageIdentifier is not $id"
    [ "$(field PackageVersion "$file")" = "$version" ] || fail "$file: PackageVersion is not $version"
  done

  installer="$dir/$id.installer.yaml"
  [ -f "$installer" ] || continue
  while read -r hash; do
    [[ $hash =~ ^[0-9A-F]{64}$ ]] || fail "$installer: InstallerSha256 '$hash' is not 64 upper-case hex digits"
  done < <(sed -n 's/^ *InstallerSha256: *//p' "$installer")
  while read -r url; do
    [[ $url == https://github.com/eventb-rossi/*/releases/download/* ]] ||
      fail "$installer: InstallerUrl '$url' is not an eventb-rossi release asset"
  done < <(sed -n 's/^ *InstallerUrl: *//p' "$installer")
done

# One schema per manifest type, at the ManifestVersion the files declare.
for type in version installer defaultLocale; do
  files=()
  while read -r file; do files+=("$file"); done < <(grep -l -x "ManifestType: $type" -r manifests | LC_ALL=C sort)
  [ ${#files[@]} -gt 0 ] || continue
  schema_version=$(field ManifestVersion "${files[0]}")
  "${check[@]}" --schemafile "$SCHEMAS/v$schema_version/manifest.$type.$schema_version.json" "${files[@]}" || status=1
done

exit "$status"
