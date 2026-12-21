#!/bin/bash
set -euo pipefail

app_name='AQP Display.app'
cli_name=aqp-display
app_archive=AQP-Display-app-arm64.tar.gz
cli_archive=aqp-display-cli-arm64.tar.gz
release_url=https://github.com/PedValme/aqp-display/releases
system_app_dir=/Applications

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

app_exists() {
  [[ -e "$1/$app_name" || -L "$1/$app_name" ]]
}

select_app_dir() {
  app_dir=$system_app_dir
  if app_exists "$system_app_dir"; then
    if app_exists "$HOME/Applications"; then
      die "Found $system_app_dir/$app_name and $HOME/Applications/$app_name. Remove the copy you do not want to keep, then retry."
    fi
  elif app_exists "$HOME/Applications" || [[ ! -w "$system_app_dir" || ! -x "$system_app_dir" ]]; then
    app_dir="$HOME/Applications"
  fi
  if [[ -e "$app_dir" || -L "$app_dir" ]]; then
    [[ -d "$app_dir" && -w "$app_dir" && -x "$app_dir" ]] ||
      die "Cannot install in $app_dir. Write and search access to the folder are required."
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
  cli_dir="$HOME/.local/bin"
  mkdir -p "$app_dir" "$cli_dir"
  app_stage=$(mktemp -d "$app_dir/.aqp-display.XXXXXX")
  cli_stage=$(mktemp -d "$cli_dir/.aqp-display.XXXXXX")
  mkdir "$app_stage/new" "$app_stage/previous" "$cli_stage/new" "$cli_stage/previous"

  ditto "$download_dir/app/$app_name" "$app_stage/new/$app_name"
  install -m 755 "$download_dir/cli/$cli_name" "$cli_stage/new/$cli_name"
  clear_quarantine "$app_stage/new/$app_name"
  clear_quarantine "$cli_stage/new/$cli_name"
  codesign --verify --strict "$app_stage/new/$app_name" ||
    die 'The staged app failed signature verification.'

  [[ ! -d "$cli_dir/$cli_name" || -L "$cli_dir/$cli_name" ]] ||
    die "Cannot replace the directory $cli_dir/$cli_name."
  quit_app
  # Keep both backups until both staged replacements have been moved into place.
  replacing=1
  if [[ -e "$app_dir/$app_name" || -L "$app_dir/$app_name" ]]; then
    mv -f "$app_dir/$app_name" "$app_stage/previous/"
  fi
  if [[ -e "$cli_dir/$cli_name" || -L "$cli_dir/$cli_name" ]]; then
    mv -f "$cli_dir/$cli_name" "$cli_stage/previous/"
  fi
  mv -f "$app_stage/new/$app_name" "$app_dir/"
  mv -f "$cli_stage/new/$cli_name" "$cli_dir/"
  replacing=0

  printf 'Installed %s\nInstalled %s\n' "$app_dir/$app_name" "$cli_dir/$cli_name"
  if ! open -a "$app_dir/$app_name"; then
    printf 'Open AQP Display from %s.\n' "$app_dir/$app_name"
  fi
  case ":${PATH:-}:" in
    *":$cli_dir:"*|*":$cli_dir/:"*) ;;
    *) printf '%s\n' "Add this line to your shell startup file: export PATH=\"\$HOME/.local/bin:\$PATH\"" ;;
  esac
  printf '%s\n' 'Open AQP Display in the menu bar. For an external monitor, choose “Add More Scales…” if available.' \
    'You can also use ~/.local/bin/aqp-display override install <display>.'
}

purge_support() {
  local support=$1 backups=$2 overrides="$1/overrides" entry
  [[ -e "$support" ]] || return 0
  for entry in "$support"/* "$support"/.[!.]* "$support"/..?*; do
    [[ $entry == "$overrides" ]] || rm -rf "$entry"
  done
  # Remove only empty directories so files created during uninstall are safe too.
  if [[ -z "$backups" && -d "$overrides" && ! -L "$overrides" ]]; then
    find "$overrides" -depth -type d -empty -delete
  fi
  if [[ -e "$overrides" || -L "$overrides" ]]; then
    printf 'Purged saved data. Override backups were kept in %s.\n' "$overrides"
  else
    rmdir "$support"
    printf 'Removed %s.\n' "$support"
  fi
}

uninstall_release() {
  local support=$1 purge=$2 mode=$3 dir overrides="$1/overrides" backups=''
  local agent_label=com.aqpintelligence.display.open-at-login
  local agent="$HOME/Library/LaunchAgents/$agent_label.plist"
  if [[ $purge == --purge && -L "$support" ]]; then
    die "Cannot purge $support because it is a symbolic link."
  fi
  for dir in "$system_app_dir" "$HOME/Applications"; do
    if app_exists "$dir"; then
      [[ -w "$dir" && -x "$dir" ]] ||
        die "Cannot remove $dir/$app_name without write and search access to its folder."
    fi
  done
  if [[ -e "$overrides" || -L "$overrides" ]]; then
    backups=$(find "$overrides" ! -type d -print) ||
      die "Cannot check for override backups in $overrides."
    if [[ -n "$backups" ]]; then
      printf 'Override backups will be kept in %s.\n' "$overrides"
      printf '%s\n' 'To restore the old scale list before uninstalling, use “Undo Scale List Change…” in the menu or run:' \
        "  \"$HOME/.local/bin/aqp-display\" override undo <display>"
    fi
  fi
  if [[ $mode != --test-uninstall ]]; then quit_app; fi
  for dir in "$system_app_dir" "$HOME/Applications"; do
    if app_exists "$dir"; then
      rm -rf "${dir:?}/$app_name"
      printf 'Removed %s\n' "$dir/$app_name"
    fi
  done
  rm -f "$HOME/.local/bin/$cli_name"
  printf 'CLI removed from %s\n' "$HOME/.local/bin"
  if [[ -f "$agent" && ! -L "$agent" &&
        $(/usr/bin/plutil -extract Label raw -expect string -n "$agent" 2>/dev/null && printf '.') == "$agent_label." ]]; then
    rm -f "$agent"
    printf 'Removed %s\n' "$agent"
  fi
  if [[ $purge == --purge ]]; then
    purge_support "$support" "$backups"
  else
    printf 'Kept %s. Use --uninstall --purge to remove saved data while keeping any override backups.\n' "$support"
  fi
  printf '%s\n' 'A leftover “AQP Display” entry may remain in System Settings → General → Login Items, where you can remove it.'
}

main() {
  local mode=${1:-} support="$HOME/Library/Application Support/aqp-display"
  if (( EUID == 0 )) || [[ $mode == --test-root ]]; then
    die 'Run this installer without sudo.'
  fi
  require_supported_mac
  trap cleanup EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM

  case "$mode" in
    --uninstall|--test-uninstall)
      [[ $# == 1 || ( $# == 2 && $2 == --purge ) ]] || die 'Usage: install.sh --uninstall [--purge]'
      if [[ $mode == --test-uninstall ]]; then
        [[ -n ${AQP_DISPLAY_TEST_DIR:-} ]] || die 'A test fixture directory is required.'
        HOME="$AQP_DISPLAY_TEST_DIR/home"
        system_app_dir="$AQP_DISPLAY_TEST_DIR/Applications"
        support="$AQP_DISPLAY_TEST_DIR/support"
      fi
      lock_install
      uninstall_release "$support" "${2:-}" "$mode"
      return
      ;;
    --verify-only) [[ $# == 1 ]] || die 'Usage: install.sh --verify-only' ;;
    '') [[ $# == 0 ]] || die 'Usage: install.sh [--uninstall [--purge] | --verify-only]' ;;
    *) die 'Usage: install.sh [--uninstall [--purge] | --verify-only]' ;;
  esac

  if [[ -z "$mode" ]]; then
    lock_install
    select_app_dir
  fi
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
    install_release
  fi
}

# Read the entire command before doing any work when piped from curl.
{ main "$@"; }
