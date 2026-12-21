#!/bin/bash
set -euo pipefail

fixture=$(mktemp -d "${TMPDIR:-/tmp}/aqp-display-test.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
app_archive=AQP-Display-app-arm64.tar.gz
cli_archive=aqp-display-cli-arm64.tar.gz
app_dir="$fixture/payload/AQP Display.app"
mkdir -p "$app_dir/Contents/MacOS" "$fixture/release" "$fixture/tmp"
printf '#!/bin/bash\nexit 0\n' > "$app_dir/Contents/MacOS/AQPDisplayMenu"
cp scripts/Info.plist "$app_dir/Contents/Info.plist"
cp "$app_dir/Contents/MacOS/AQPDisplayMenu" "$fixture/payload/aqp-display"
chmod 755 "$app_dir/Contents/MacOS/AQPDisplayMenu" "$fixture/payload/aqp-display"
COPYFILE_DISABLE=1 tar -czf "$fixture/release/$app_archive" -C "$fixture/payload" 'AQP Display.app'
COPYFILE_DISABLE=1 tar -czf "$fixture/release/$cli_archive" -C "$fixture/payload" aqp-display
(
  cd "$fixture/release"
  /usr/bin/openssl dgst -sha256 -r "$app_archive" "$cli_archive" | sed 's/ \*/  /' > SHA256SUMS
)

verify_fixture() {
  TMPDIR="$fixture/tmp" AQP_DISPLAY_RELEASE_DIR="$fixture/release" \
    /bin/bash -s -- --verify-only < install.sh
}

verify_fixture
printf '%s\n' 'corrupt archive' > "$fixture/release/$cli_archive"
if verify_fixture > "$fixture/error" 2>&1 ||
  ! grep -Fq "Checksum verification failed for $cli_archive" "$fixture/error"; then
  cat "$fixture/error" >&2
  printf '%s\n' 'The installer did not reject the corrupt CLI archive as expected.' >&2
  exit 1
fi
if [[ -n $(ls -A "$fixture/tmp") ]]; then
  printf '%s\n' 'The installer left temporary files.' >&2
  exit 1
fi

if /bin/bash -s -- --test-root < install.sh > "$fixture/error" 2>&1 ||
  ! grep -Fq 'Run this installer without sudo.' "$fixture/error"; then
  cat "$fixture/error" >&2
  printf '%s\n' 'The installer did not refuse root as expected.' >&2
  exit 1
fi

purge_fixture() {
  AQP_DISPLAY_TEST_DIR="$fixture" /bin/bash -s -- --test-uninstall --purge < install.sh
}

system_app="$fixture/Applications/AQP Display.app"
user_app="$fixture/home/Applications/AQP Display.app"
cli="$fixture/home/.local/bin/aqp-display"
support="$fixture/support"
backup="$support/overrides/display/.original"
agent_label=com.aqpintelligence.display.open-at-login
agent="$fixture/home/Library/LaunchAgents/$agent_label.plist"
mkdir -p "$system_app" "$user_app" "${cli%/*}" "${backup%/*}" "$support/settings" "${agent%/*}"
plutil -create xml1 "$agent"
plutil -insert Label -string "$agent_label" "$agent"
printf '%s\n' 'original scale list' > "$backup"
touch "$cli" "$support/settings/scales" "$support/.preferences"
purge_fixture > "$fixture/output"
if [[ ! -f "$backup" || $(cat "$backup") != 'original scale list' ||
      -e "$support/settings" || -e "$support/.preferences" ||
      -e "$system_app" || -e "$user_app" || -e "$cli" || -e "$agent" ]] ||
  ! awk '
    /Undo Scale List Change/ { hint = NR }
    /CLI removed/ { cli = NR }
    /Override backups were kept/ { kept = 1 }
    END { exit !(hint && cli > hint && kept) }
  ' "$fixture/output"; then
  cat "$fixture/output" >&2
  printf '%s\n' 'Purge did not remove the installation and saved data while preserving the backup.' >&2
  exit 1
fi

rm "$backup"
plutil -create xml1 "$agent"
plutil -insert Label -string example.foreign "$agent"
purge_fixture
if [[ ! -f "$agent" ]]; then
  printf '%s\n' 'Uninstall removed a LaunchAgent that is not its own.' >&2
  exit 1
fi
if [[ -e "$support" ]]; then
  printf '%s\n' 'Purge left a support folder with no backups.' >&2
  exit 1
fi
