#!/usr/bin/env bash
# Builds dist/MacQoL.app for this Mac. With --universal, for Apple silicon and Intel (needs Xcode).
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="MacQoL"
APP_BUNDLE="dist/${APP_NAME}.app"
# Created by ./scripts/create-signing-cert.sh; signing with it keeps macOS permissions across rebuilds
SIGN_IDENTITY="${MACQOL_SIGN_IDENTITY:-MacQoL Local Signing}"

BUILD_OPTIONS=(-c release)
if [[ "${1:-}" == "--universal" ]]; then
    BUILD_OPTIONS+=(--arch arm64 --arch x86_64)
fi

echo "Building ${APP_NAME} (release)..."
swift build "${BUILD_OPTIONS[@]}"
BUILD_DIR="$(swift build "${BUILD_OPTIONS[@]}" --show-bin-path)"

echo "Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

cp "${BUILD_DIR}/${APP_NAME}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
# The debug symbols name folders on this Mac, the user's included
strip -S -x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
cp "Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"

if security find-identity -p codesigning 2>/dev/null | grep -qF "\"${SIGN_IDENTITY}\""; then
    echo "Signing ${APP_BUNDLE} with \"${SIGN_IDENTITY}\"..."
    SIGN_OPTIONS=(--force --deep)
    if [[ "${SIGN_IDENTITY}" == "Developer ID Application"* ]]; then
        SIGN_OPTIONS+=(--options runtime --timestamp) # Apple only notarizes apps signed this way
    fi
    codesign "${SIGN_OPTIONS[@]}" --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
else
    echo "Signing ${APP_BUNDLE} (ad-hoc)..."
    codesign --force --deep --sign - "${APP_BUNDLE}"
    echo "Note: an ad-hoc signature changes with every build, so macOS asks for Accessibility again."
    echo "      Run ./scripts/create-signing-cert.sh once to keep the permission across rebuilds."
fi

echo "Done! App bundle ready at: $(pwd)/${APP_BUNDLE}"
echo "To run:     open \"$(pwd)/${APP_BUNDLE}\""
echo "To install: cp -R \"$(pwd)/${APP_BUNDLE}\" /Applications/"
