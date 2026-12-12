#!/usr/bin/env bash
# Verify the actual downloadable files without changing /Applications or user preferences.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${ROOT}/App/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${ROOT}/App/Info.plist")"
ASSETS="$(cd "${1:-${ROOT}/build/releases/v${VERSION}}" && pwd)"
NAME="TTS-${VERSION}-macOS-universal"
mkdir -p "${ROOT}/build"
TEMP="$(mktemp -d "${ROOT}/build/verify.XXXXXX")"
MOUNT="${TEMP}/volume"
mounted=0
clean_up() {
  if (( mounted )); then
    /usr/bin/hdiutil detach "${MOUNT}" -quiet || { echo "Could not detach ${MOUNT}" >&2; return 1; }
  fi
  rm -rf "${TEMP}"
}
trap clean_up EXIT

verify_app() {
  local app="$1" exe="$1/Contents/MacOS/TTS" plist="$1/Contents/Info.plist" arch
  [[ -x "$exe" ]]
  /usr/bin/plutil -lint "$plist"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" == com.yuzhou4tc.tts ]]
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" == "${VERSION}" ]]
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")" == "${BUILD}" ]]
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist")" == 15.0 ]]
  /usr/bin/codesign --verify --strict --deep --all-architectures "$app"
  for arch in arm64 x86_64; do
    /usr/bin/lipo "$exe" -verify_arch "$arch"
    /usr/bin/vtool -arch "$arch" -show-build "$exe" | grep -Eq 'minos 15\.0([.]0)?$'
    /usr/bin/otool -arch "$arch" -L "$exe" | awk '
      NR > 1 && $1 !~ /^\/(System\/Library|usr\/lib)\// && $1 !~ /^@rpath\/libswift[^\/]*\.dylib$/ {
        print "Unexpected runtime dependency: " $1 > "/dev/stderr"; bad=1
      } END { exit bad }'
  done
  for file in AppIcon.icns MenuBarIconTemplate.png ProviderIcon-{codex,grok,deepseek,minimax,antigravity}.svg \
              ProviderIcons-NOTICE.txt CodexAccountSwitcher-NOTICE.txt cc-switch-usage.sql; do
    [[ -s "$app/Contents/Resources/$file" ]] || { echo "Missing resource: $file" >&2; return 1; }
  done
  if [[ -n "$(find "$app" -type l -print -quit)" ]]; then
    echo "Unexpected symlink inside app" >&2
    return 1
  fi
  # The self-test exits before global shortcut and account initialization. It needs a GUI login.
  if [[ "${TTS_VERIFY_LAUNCH:-0}" == 1 ]]; then
    local home
    home="$(mktemp -d "${TEMP}/home.XXXXXX")"
    HOME="$home" CFFIXED_USER_HOME="$home" "$exe" --verify-installation | grep -F "TTS installation check passed (${VERSION})"
  fi
}

(
  cd "${ASSETS}"
  /usr/bin/shasum -a 256 "${NAME}.dmg" "${NAME}.zip" INSTALL.md | cmp - SHA256SUMS.txt
)
cmp "${ASSETS}/INSTALL.md" "${ROOT}/docs/INSTALL.md"
/usr/bin/ditto -x -k "${ASSETS}/${NAME}.zip" "${TEMP}/zip"
verify_app "${TEMP}/zip/TTS.app"
/usr/bin/hdiutil verify "${ASSETS}/${NAME}.dmg" -quiet
/usr/bin/hdiutil attach "${ASSETS}/${NAME}.dmg" -readonly -nobrowse -noautoopen -mountpoint "${MOUNT}" -quiet
mounted=1
[[ "$(readlink "${MOUNT}/Applications")" == /Applications ]]
cmp "${MOUNT}/安装说明.md" "${ASSETS}/INSTALL.md"
verify_app "${MOUNT}/TTS.app"
diff -qr "${TEMP}/zip/TTS.app" "${MOUNT}/TTS.app"
echo "Verified TTS ${VERSION} (${BUILD}), arm64 + x86_64, DMG + ZIP."
