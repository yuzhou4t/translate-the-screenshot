#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${ROOT_DIR}/App/Info.plist")"
OUTPUT_DIR="${ROOT_DIR}/build/releases/v${VERSION}"
APP_DIR="${ROOT_DIR}/build/distribution/TTS.app"
ASSET_NAME="TTS-${VERSION}-macOS-universal"

# Never distribute the developer's local signing identity, credentials or configuration.
TTS_UNIVERSAL=1 TTS_CODESIGN_IDENTITY=- "${ROOT_DIR}/scripts/build_app.sh"
STAGING_DIR="$(mktemp -d "${ROOT_DIR}/build/package.XXXXXX")"
trap 'rm -rf "${STAGING_DIR}"' EXIT
mkdir -p "${STAGING_DIR}/image" "${STAGING_DIR}/assets"
/usr/bin/ditto -c -k --norsrc --keepParent "${APP_DIR}" "${STAGING_DIR}/assets/${ASSET_NAME}.zip"
cp "${ROOT_DIR}/docs/INSTALL.md" "${STAGING_DIR}/assets/INSTALL.md"

/usr/bin/ditto --norsrc "${APP_DIR}" "${STAGING_DIR}/image/TTS.app"
ln -s /Applications "${STAGING_DIR}/image/Applications"
cp "${ROOT_DIR}/docs/INSTALL.md" "${STAGING_DIR}/image/安装说明.md"
/usr/bin/hdiutil create -volname "TTS ${VERSION}" -srcfolder "${STAGING_DIR}/image" \
  -format UDZO "${STAGING_DIR}/assets/${ASSET_NAME}.dmg"

(
  cd "${STAGING_DIR}/assets"
  /usr/bin/shasum -a 256 "${ASSET_NAME}.dmg" "${ASSET_NAME}.zip" INSTALL.md > SHA256SUMS.txt
)
"${ROOT_DIR}/scripts/verify_release.sh" "${STAGING_DIR}/assets"
mkdir -p "${OUTPUT_DIR}"
mv "${STAGING_DIR}/assets/"* "${OUTPUT_DIR}/"
echo "Release assets: ${OUTPUT_DIR}"
