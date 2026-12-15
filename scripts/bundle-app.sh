#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
swift build --configuration release "$@" --product AQPDisplayMenu
bin_dir=$(swift build --configuration release "$@" --show-bin-path)

app=${AQP_DISPLAY_APP_PATH:-"$PWD/build/AQP Display.app"}
mkdir -p "$app/Contents/MacOS"
install -m 755 "$bin_dir/AQPDisplayMenu" "$app/Contents/MacOS/AQPDisplayMenu"
install -m 644 scripts/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
printf '%s\n' "$app"
