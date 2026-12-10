#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.." || exit

scratch_path="$PWD/.build-release"
swift build --configuration release --scratch-path "$scratch_path" --product aqp-display
bin_path=$(swift build --configuration release --scratch-path "$scratch_path" --show-bin-path)

install_dir="$HOME/.local/bin"
install_path="$install_dir/aqp-display"
mkdir -p "$install_dir"

temp_path=$(mktemp "$install_dir/.aqp-display.XXXXXX")
cleanup() {
  rm -f "$temp_path"
}
trap cleanup EXIT

cp "$bin_path/aqp-display" "$temp_path"
chmod 755 "$temp_path"
mv -f "$temp_path" "$install_path"

printf '%s\n' "$install_path"
"$install_path" --help | head -1
