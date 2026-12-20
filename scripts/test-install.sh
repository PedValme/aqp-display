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
