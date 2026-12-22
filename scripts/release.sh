#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ $# -ne 1 || ! $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo 'Usage: scripts/release.sh <major.minor.patch>' >&2
  exit 1
fi
version=$1
bundle_version=$(plutil -extract CFBundleShortVersionString raw scripts/Info.plist)
if [[ "$version" != "$bundle_version" ]]; then
  printf 'Version %s does not match CFBundleShortVersionString (%s) in scripts/Info.plist.\n' \
    "$version" "$bundle_version" >&2
  exit 1
fi
tree_status=$(git status --porcelain --untracked-files=all)
if [[ -n "$tree_status" ]]; then
  echo 'A clean working tree is required to build a release.' >&2
  exit 1
fi
if [[ $(git symbolic-ref --quiet --short HEAD) != main ]]; then
  echo 'Releases must be built from the main branch.' >&2
  exit 1
fi
commit=$(git rev-parse HEAD)
if ! remote_commit=$(git rev-parse --verify refs/remotes/origin/main) || [[ "$commit" != "$remote_commit" ]]; then
  echo 'HEAD must match origin/main. Fetch origin and sync main before releasing.' >&2
  exit 1
fi

./check

if [[ -L build || -L build/release ]]; then
  echo 'build and build/release must be directories inside the repository.' >&2
  exit 1
fi
mkdir -p build
staging=$(mktemp -d "$PWD/build/.release.XXXXXX")
trap 'rm -rf "$staging"' EXIT

mkdir "$staging/dmg" "$staging/cli" "$staging/assets" "$staging/tmp"
export TMPDIR="$staging/tmp"
build_args=(--arch arm64 --scratch-path "$staging/swift")
AQP_DISPLAY_APP_PATH="$staging/dmg/AQP Display.app" scripts/bundle-app.sh "${build_args[@]}"
swift build --configuration release "${build_args[@]}" --product aqp-display
bin_dir=$(swift build --configuration release "${build_args[@]}" --show-bin-path)

ln -s /Applications "$staging/dmg/Applications"
hdiutil create -format UDZO -volname 'AQP Display' -srcfolder "$staging/dmg" "$staging/assets/AQP-Display.dmg"
codesign --sign - --identifier com.aqpintelligence.display.dmg "$staging/assets/AQP-Display.dmg"

COPYFILE_DISABLE=1 tar -czf "$staging/assets/AQP-Display-app-arm64.tar.gz" \
  --uid 0 --gid 0 --uname root --gname wheel -C "$staging/dmg" 'AQP Display.app'

install -m 755 "$bin_dir/aqp-display" "$staging/cli/aqp-display"
codesign --force --sign - "$staging/cli/aqp-display"
COPYFILE_DISABLE=1 tar -czf "$staging/assets/aqp-display-cli-arm64.tar.gz" \
  --uid 0 --gid 0 --uname root --gname wheel -C "$staging/cli" aqp-display

(
  cd "$staging/assets"
  shasum -a 256 AQP-Display.dmg AQP-Display-app-arm64.tar.gz aqp-display-cli-arm64.tar.gz > SHA256SUMS
)
rm -rf build/release
mkdir build/release
mv -f "$staging/assets/"* build/release/

printf '\nRelease assets are in build/release/. To publish from the repository root, run:\n'
printf 'gh release create v%s build/release/AQP-Display.dmg build/release/AQP-Display-app-arm64.tar.gz build/release/aqp-display-cli-arm64.tar.gz build/release/SHA256SUMS --target %s --generate-notes\n' \
  "$version" "$commit"
printf '\nThe files and tag of a published release cannot be changed: check the files first. Then update the Homebrew formula:\n'
printf 'scripts/update-formula.sh %s   # copy build/release/aqp-display.rb to Formula/ in the tap and push it\n' "$version"
printf 'scripts/update-formula.sh --check %s\n' "$version"
