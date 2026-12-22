#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
usage() {
  printf '%s\n' 'Usage: scripts/update-formula.sh [--check] <major.minor.patch>' \
    '  --check  compare the formula published in the tap with the published release' >&2
  exit 1
}
check=''
if [[ ${1:-} == --check ]]; then check=1; shift; fi
if [[ $# != 1 || ! $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then usage; fi

cli_archive=aqp-display-cli-arm64.tar.gz
app_archive=AQP-Display-app-arm64.tar.gz

render_formula() { # <version> <cli sha256> <app sha256>
  local release_url="https://github.com/PedValme/aqp-display/releases/download/v$1" sum
  for sum in "$2" "$3"; do
    if [[ ! $sum =~ ^[0-9a-f]{64}$ ]]; then
      printf 'Missing or invalid SHA-256 for a release archive: "%s"\n' "$sum" >&2
      return 1
    fi
  done
  sed -e "s|@RELEASE_URL@|$release_url|g" -e "s|@VERSION@|$1|g" \
    -e "s|@CLI_SHA256@|$2|g" -e "s|@APP_SHA256@|$3|g" packaging/homebrew/aqp-display.rb
}

if [[ -n $check ]]; then
  # GitHub computes each asset's digest from the bytes it serves.
  digest() {
    gh api "repos/PedValme/aqp-display/releases/tags/v$1" \
      --jq ".assets[] | select(.name == \"$2\") | .digest | ltrimstr(\"sha256:\")"
  }
  work=$(mktemp -d "${TMPDIR:-/tmp}/aqp-display-formula.XXXXXX")
  trap 'rm -rf "$work"' EXIT
  cli_sum=$(digest "$1" "$cli_archive")
  app_sum=$(digest "$1" "$app_archive")
  render_formula "$1" "$cli_sum" "$app_sum" > "$work/expected.rb"
  gh api -H 'Accept: application/vnd.github.raw+json' \
    repos/PedValme/homebrew-tap/contents/Formula/aqp-display.rb > "$work/published.rb"
  if ! diff -u "$work/expected.rb" "$work/published.rb"; then
    printf 'The published formula does not match release v%s.\n' "$1" >&2
    exit 1
  fi
  printf 'The published formula matches release v%s.\n' "$1"
  exit 0
fi

release_dir=build/release
cli_sum=$(/usr/bin/openssl dgst -sha256 -r < "$release_dir/$cli_archive")
app_sum=$(/usr/bin/openssl dgst -sha256 -r < "$release_dir/$app_archive")
output=$(mktemp "$release_dir/.aqp-display.rb.XXXXXX")
trap 'rm -f "$output"' EXIT

render_formula "$1" "${cli_sum%% *}" "${app_sum%% *}" > "$output"
chmod 644 "$output"
mv -f "$output" "$release_dir/aqp-display.rb"
printf '%s\n' "$release_dir/aqp-display.rb"
