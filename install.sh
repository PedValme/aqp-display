#!/bin/bash
set -euo pipefail

app_name='AQP Display.app'
cli_name=aqp-display
app_archive=AQP-Display-app-arm64.tar.gz
cli_archive=aqp-display-cli-arm64.tar.gz
release_url=https://github.com/PedValme/aqp-display/releases

download_dir=''
app_stage=''
cli_stage=''
lock_dir=''
replacing=0

die() {
  printf 'AQP Display: %s\n' "$*" >&2
  exit 1
}

require_supported_mac() {
  local macos
  [[ $(uname -s) == Darwin ]] || die 'Requires macOS 14 or later on Apple Silicon.'
  macos=$(sw_vers -productVersion)
  if [[ ! ${macos%%.*} =~ ^[0-9]+$ || ${macos%%.*} -lt 14 ]] ||
    [[ $(uname -m) != arm64 && $(sysctl -n hw.optional.arm64 2>/dev/null) != 1 ]]; then
    die 'Requires macOS 14 or later on Apple Silicon.'
  fi
}

quit_app() {
  local attempt=0
  while pgrep -qx -u "$UID" AQPDisplayMenu; do
    if (( attempt == 0 )); then
      # The process may exit between pgrep and pkill.
      pkill -TERM -x -u "$UID" AQPDisplayMenu || true
    fi
    (( attempt < 10 )) || die 'Quit AQP Display from its menu, then try again.'
    sleep 1
    attempt=$((attempt + 1))
  done
}

select_app_dir() {
  app_dir=/Applications
  if [[ ! -w "$app_dir" || ! -x "$app_dir" ]]; then
    app_dir="$HOME/Applications"
  fi
}

fetch_release() {
  local version=${AQP_DISPLAY_VERSION:-} base asset
  if [[ -n "$version" ]]; then
    [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
      die 'Set AQP_DISPLAY_VERSION to a version such as 0.1.1.'
    base="$release_url/download/v$version"
  else
    base="$release_url/latest/download"
  fi

  for asset in SHA256SUMS "$app_archive" "$cli_archive"; do
    curl -q -fsSL --proto '=https' --proto-redir '=https' -o "$download_dir/$asset" "$base/$asset" ||
      die "Could not download $asset from $base."
  done
}

verify_archive() {
  local archive=$1 digest actual
  digest=$(awk -v name="$archive" '
    $2 == name || $2 == "*" name { count++; hash = $1 }
    END {
      if (count != 1 || length(hash) != 64 || hash ~ /[^0-9a-fA-F]/) exit 1
      print tolower(hash)
    }
  ' SHA256SUMS) || die "Missing or invalid checksum for $archive."
  actual=$(/usr/bin/openssl dgst -sha256 -r < "$archive")
  [[ ${actual%% *} == "$digest" ]] || die "Checksum verification failed for $archive."
}

unpack_release() (
  cd "$download_dir"
  verify_archive "$app_archive"
  verify_archive "$cli_archive"
  mkdir app cli
  COPYFILE_DISABLE=1 tar -xzf "$app_archive" -C app
  COPYFILE_DISABLE=1 tar -xzf "$cli_archive" -C cli
  local app_executable="app/$app_name/Contents/MacOS/AQPDisplayMenu"
  [[ -d "app/$app_name" && ! -L "app/$app_name" &&
     -f "app/$app_name/Contents/Info.plist" &&
     -f "$app_executable" && ! -L "$app_executable" && -x "$app_executable" ]] ||
    die 'The app archive is incomplete.'
  [[ -f "cli/$cli_name" && ! -L "cli/$cli_name" && -x "cli/$cli_name" ]] ||
    die 'The CLI archive is incomplete.'
)

clear_quarantine() {
  local attributes
  # xattr can return an error if there is no quarantine attribute to delete.
  xattr -drs com.apple.quarantine "$1" 2>/dev/null || true
  attributes=$(xattr -rs "$1")
  [[ $attributes != *com.apple.quarantine* ]] || die "Could not clear quarantine on $1."
}

restore_previous() {
  local stage=$1 destination=$2 name=$3
  # A missing staged copy means the replacement was moved into place.
  if [[ ! -e "$stage/new/$name" ]]; then
    mv -f "$destination/$name" "$stage/new/" || return 1
  fi
  if [[ -e "$stage/previous/$name" || -L "$stage/previous/$name" ]]; then
    mv -f "$stage/previous/$name" "$destination/" || return 1
  fi
}

clean_stage() {
  local stage=$1 destination=$2 name=$3
  [[ -n "$stage" ]] || return 0
  if (( replacing )) && ! restore_previous "$stage" "$destination" "$name"; then
    printf 'Could not restore %s. Check %s for the previous copy.\n' "$name" "$stage" >&2
    return 1
  fi
  rm -rf "$stage"
}

cleanup() {
  local status=$?
  trap '' HUP INT TERM
  clean_stage "$app_stage" "${app_dir:-}" "$app_name" || status=1
  clean_stage "$cli_stage" "${cli_dir:-}" "$cli_name" || status=1
  if [[ -n "$download_dir" ]]; then rm -rf "$download_dir" || status=1; fi
  if [[ -n "$lock_dir" ]]; then rmdir "$lock_dir" || status=1; fi
  exit "$status"
}

lock_install() {
  local path="$HOME/.aqp-display-install.lock"
  mkdir "$path" 2>/dev/null ||
    die "Could not lock the installer. If no installer is running, remove the empty directory $path and retry."
  lock_dir=$path
}

install_release() {
  select_app_dir
  cli_dir="$HOME/.local/bin"
  mkdir -p "$app_dir" "$cli_dir"
  app_stage=$(mktemp -d "$app_dir/.aqp-display.XXXXXX")
  cli_stage=$(mktemp -d "$cli_dir/.aqp-display.XXXXXX")
  mkdir "$app_stage/new" "$app_stage/previous" "$cli_stage/new" "$cli_stage/previous"

  ditto "$download_dir/app/$app_name" "$app_stage/new/$app_name"
  install -m 755 "$download_dir/cli/$cli_name" "$cli_stage/new/$cli_name"
  clear_quarantine "$app_stage/new/$app_name"
  clear_quarantine "$cli_stage/new/$cli_name"

  [[ ! -d "$cli_dir/$cli_name" || -L "$cli_dir/$cli_name" ]] ||
    die "Cannot replace the directory $cli_dir/$cli_name."
  quit_app
  # Keep both backups until the staged replacements have been moved in and opened.
  replacing=1
  if [[ -e "$app_dir/$app_name" || -L "$app_dir/$app_name" ]]; then
    mv -f "$app_dir/$app_name" "$app_stage/previous/"
  fi
  if [[ -e "$cli_dir/$cli_name" || -L "$cli_dir/$cli_name" ]]; then
    mv -f "$cli_dir/$cli_name" "$cli_stage/previous/"
  fi
  mv -f "$app_stage/new/$app_name" "$app_dir/"
  mv -f "$cli_stage/new/$cli_name" "$cli_dir/"
  open -a "$app_dir/$app_name" || die 'Could not open the new app. Restoring the previous installation.'
  replacing=0

  printf 'Installed and opened %s\nInstalled %s\n' "$app_dir/$app_name" "$cli_dir/$cli_name"
  case ":${PATH:-}:" in
    *":$cli_dir:"*|*":$cli_dir/:"*) ;;
    *) printf '%s\n' "Add this line to your shell startup file: export PATH=\"\$HOME/.local/bin:\$PATH\"" ;;
  esac
  printf '%s\n' 'Open AQP Display in the menu bar. For an external monitor, choose “Add More Scales…” if available.' \
    'You can also use ~/.local/bin/aqp-display override install <display>.'
}

uninstall_release() {
  local app_path support="$HOME/Library/Application Support/aqp-display"
  select_app_dir
  app_path="$app_dir/$app_name"
  if [[ ! -e "$app_path" && ! -L "$app_path" ]]; then
    # The app may have been installed when Applications permissions differed.
    if [[ $app_dir == /Applications ]]; then
      app_path="$HOME/Applications/$app_name"
    else
      app_path="/Applications/$app_name"
    fi
  fi
  printf '%s\n' 'Before uninstalling, restore the old scale list with “Undo Scale List Change…” if available,' \
    'or run ~/.local/bin/aqp-display override undo <display>.'
  if [[ -e "$app_path" || -L "$app_path" ]]; then
    [[ -w "${app_path%/*}" ]] || die "Cannot remove $app_path without write access to its folder."
  fi
  quit_app
  if [[ -e "$app_path" || -L "$app_path" ]]; then
    rm -rf "$app_path"
    printf 'Removed %s\n' "$app_path"
  fi
  rm -f "$HOME/.local/bin/$cli_name"
  printf 'CLI removed from %s\n' "$HOME/.local/bin"
  if [[ ${1:-} == --purge ]]; then
    rm -rf "$support"
    printf 'Removed %s, including saved scales and override backups.\n' "$support"
  else
    printf 'Kept %s (saved scales and override backups). Use --uninstall --purge to remove it.\n' "$support"
  fi
}

main() {
  require_supported_mac
  trap cleanup EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM

  case "${1:-}" in
    --uninstall)
      [[ $# == 1 || ( $# == 2 && $2 == --purge ) ]] || die 'Usage: install.sh --uninstall [--purge]'
      lock_install
      uninstall_release "${2:-}"
      return
      ;;
    --verify-only) [[ $# == 1 ]] || die 'Usage: install.sh --verify-only' ;;
    '') [[ $# == 0 ]] || die 'Usage: install.sh [--uninstall [--purge] | --verify-only]' ;;
    *) die 'Usage: install.sh [--uninstall [--purge] | --verify-only]' ;;
  esac

  download_dir=$(mktemp -d "${TMPDIR:-/tmp}/aqp-display.XXXXXX")
  if [[ ${1:-} == --verify-only && -n ${AQP_DISPLAY_RELEASE_DIR:-} ]]; then
    cp "$AQP_DISPLAY_RELEASE_DIR/SHA256SUMS" "$AQP_DISPLAY_RELEASE_DIR/$app_archive" \
      "$AQP_DISPLAY_RELEASE_DIR/$cli_archive" "$download_dir/"
  else
    fetch_release
  fi
  unpack_release
  if [[ ${1:-} == --verify-only ]]; then
    printf '%s\n' 'Release archives verified and extracted.'
  else
    lock_install
    install_release
  fi
}

# Read the entire command before doing any work when piped from curl.
{ main "$@"; }
