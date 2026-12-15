#!/usr/bin/env bash
# Builds the download for a GitHub release: dist/MacQoL-<version>.zip, for Apple silicon and Intel.
#
# The version is CFBundleShortVersionString in Resources/Info.plist. Needs Xcode.
#
# Without an Apple Developer account, macOS blocks the downloaded app until people allow it under
# Privacy & Security ("Open Anyway"). With one, it opens without a warning. Once:
#     xcrun notarytool store-credentials macqol
# Then for each release:
#     MACQOL_SIGN_IDENTITY="Developer ID Application: …" MACQOL_NOTARY_PROFILE=macqol ./scripts/release.sh
set -euo pipefail

cd "$(dirname "$0")/.."

APP="dist/MacQoL.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
ZIP="dist/MacQoL-${VERSION}.zip"

pack() {
    rm -f "${ZIP}"
    ditto -c -k --norsrc --noextattr --keepParent "${APP}" "${ZIP}"
}

./build.sh --universal
codesign --verify --strict "${APP}"
if strings -a - "${APP}/Contents/MacOS/MacQoL" | grep -qF "${HOME}"; then
    echo "The app still names folders on this Mac (${HOME}). Not packing it." >&2
    exit 1
fi

if [[ -n "${MACQOL_NOTARY_PROFILE:-}" ]]; then
    echo "Having Apple check the app (this takes a few minutes)..."
    pack
    xcrun notarytool submit "${ZIP}" --keychain-profile "${MACQOL_NOTARY_PROFILE}" --wait
    xcrun stapler staple "${APP}"
fi
pack

echo
echo "Version:  ${VERSION} ($(lipo -archs "${APP}/Contents/MacOS/MacQoL"))"
echo "Download: ${ZIP}"
echo "SHA-256:  $(shasum -a 256 "${ZIP}" | cut -d ' ' -f 1)"
