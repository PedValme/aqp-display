#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
if [[ $# != 1 || ! $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  printf '%s\n' 'Usage: scripts/update-formula.sh <major.minor.patch>' >&2
  exit 1
fi

release_dir=build/release
release_url="https://github.com/PedValme/aqp-display/releases/download/v$1"
cli_sum=$(/usr/bin/openssl dgst -sha256 -r < "$release_dir/aqp-display-cli-arm64.tar.gz")
app_sum=$(/usr/bin/openssl dgst -sha256 -r < "$release_dir/AQP-Display-app-arm64.tar.gz")
output=$(mktemp "$release_dir/.aqp-display.rb.XXXXXX")
trap 'rm -f "$output"' EXIT

sed -e "s|@RELEASE_URL@|$release_url|g" -e "s|@VERSION@|$1|g" \
  -e "s|@CLI_SHA256@|${cli_sum%% *}|g" -e "s|@APP_SHA256@|${app_sum%% *}|g" \
  packaging/homebrew/aqp-display.rb > "$output"
chmod 644 "$output"
mv -f "$output" "$release_dir/aqp-display.rb"
printf '%s\n' "$release_dir/aqp-display.rb"
