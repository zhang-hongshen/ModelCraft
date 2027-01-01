#!/bin/sh
set -eu

REPO="zhang-hongshen/ModelCraft"
APP_NAME="Cedar"
DMG_SEP="_"
MIN_MACOS=15
REQUIRE_ARM64=1
REQUESTED_VERSION="${MODELCRAFT_VERSION:-}"
INSTALL_DIR="${MODELCRAFT_INSTALL_DIR:-}"

info() {
  printf '%s\n' "$*"
}

fail() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"
}

check_platform() {
  os="$(uname -s)"
  [ "$os" = "Darwin" ] || fail "${APP_NAME} requires macOS (detected: $os)."

  if [ "$REQUIRE_ARM64" = "1" ]; then
    arch="$(uname -m)"
    [ "$arch" = "arm64" ] || fail "${APP_NAME} requires Apple silicon (arm64; detected: $arch)."
  fi

  if command -v sw_vers >/dev/null 2>&1; then
    macos_version="$(sw_vers -productVersion)"
    macos_major="${macos_version%%.*}"
    if [ -n "$macos_major" ] && [ "$macos_major" -lt "$MIN_MACOS" ] 2>/dev/null; then
      fail "${APP_NAME} requires macOS ${MIN_MACOS} or later (detected: $macos_version)."
    fi
  fi
}

resolve_tag() {
  if [ -n "$REQUESTED_VERSION" ]; then
    printf '%s' "$REQUESTED_VERSION"
    return
  fi

  effective_url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/${REPO}/releases/latest")" \
    || fail "Failed to resolve the latest release from GitHub."

  case "$effective_url" in
    */releases/tag/*)
      printf '%s' "${effective_url##*/}"
      ;;
    *)
      fail "Could not determine the latest release tag (got: $effective_url)."
      ;;
  esac
}

resolve_install_dir() {
  if [ -n "$INSTALL_DIR" ]; then
    mkdir -p "$INSTALL_DIR"
    [ -w "$INSTALL_DIR" ] || fail "Install directory is not writable: $INSTALL_DIR"
    printf '%s' "$INSTALL_DIR"
    return
  fi

  if [ -d "/Applications" ] && [ -w "/Applications" ]; then
    printf '%s' "/Applications"
    return
  fi

  fallback="$HOME/Applications"
  mkdir -p "$fallback"
  [ -w "$fallback" ] || fail "Neither /Applications nor $fallback is writable."
  printf '%s' "$fallback"
}

tmp_dir=""
mount_dir=""
stage=""

cleanup() {
  if [ -n "$mount_dir" ] && [ -d "$mount_dir" ]; then
    hdiutil detach "$mount_dir" -quiet 2>/dev/null || hdiutil detach "$mount_dir" -force -quiet 2>/dev/null || true
  fi
  [ -n "$stage" ] && rm -rf "$stage"
  [ -n "$tmp_dir" ] && rm -rf "$tmp_dir"
}

main() {
  check_platform
  need_cmd curl
  need_cmd hdiutil
  need_cmd ditto

  tag="$(resolve_tag)"
  version="${tag#v}"
  dmg="${APP_NAME}${DMG_SEP}${version}.dmg"
  url="https://github.com/${REPO}/releases/download/${tag}/${dmg}"

  install_dir="$(resolve_install_dir)"
  dest_app="${install_dir}/${APP_NAME}.app"

  tmp_dir="$(mktemp -d)"
  mount_dir="${tmp_dir}/mount"
  trap cleanup EXIT INT TERM

  info "Downloading ${APP_NAME} ${version}..."
  if ! curl -fsSL --progress-bar "$url" -o "${tmp_dir}/${dmg}"; then
    # Older releases use the previous package and app names.
    legacy_name="ModelCraft"
    dmg="${legacy_name}${DMG_SEP}${version}.dmg"
    url="https://github.com/${REPO}/releases/download/${tag}/${dmg}"
    curl -fsSL --progress-bar "$url" -o "${tmp_dir}/${dmg}" || fail "Failed to download $url"
    APP_NAME="$legacy_name"
    dest_app="${install_dir}/${APP_NAME}.app"
  fi

  mkdir -p "$mount_dir"
  info "Mounting ${dmg}..."
  hdiutil attach "${tmp_dir}/${dmg}" -nobrowse -readonly -quiet -mountpoint "$mount_dir" \
    || fail "Failed to mount ${dmg}."

  src_app="${mount_dir}/${APP_NAME}.app"
  [ -d "$src_app" ] || fail "DMG did not contain expected '${APP_NAME}.app'."

  # A different app may already use this name.
  if [ -e "$dest_app" ] || [ -L "$dest_app" ]; then
    installed_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$dest_app/Contents/Info.plist" 2>/dev/null || true)"
    [ "$installed_id" = "com.zhanghongshen.ModelCraft" ] || fail "A different application already exists at $dest_app."
  fi

  stage="${install_dir}/.${APP_NAME}.tmp.$$.app"
  rm -rf "$stage"
  info "Installing to ${dest_app}..."
  ditto "$src_app" "$stage"

  if command -v xattr >/dev/null 2>&1; then
    xattr -dr com.apple.quarantine "$stage" 2>/dev/null || true
  fi

  rm -rf "$dest_app"
  mv "$stage" "$dest_app"
  stage=""

  info ""
  info "Installed ${APP_NAME} ${version} to ${dest_app}"
}

main "$@"
