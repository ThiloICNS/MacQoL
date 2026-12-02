#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="MacQoL"
BUILD_DIR=".build/release"
APP_BUNDLE="dist/${APP_NAME}.app"
# Created by ./scripts/create-signing-cert.sh; signing with it keeps macOS permissions across rebuilds
SIGN_IDENTITY="${MACQOL_SIGN_IDENTITY:-MacQoL Local Signing}"

echo "Building ${APP_NAME} (release)..."
swift build -c release

echo "Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

cp "${BUILD_DIR}/${APP_NAME}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"

if security find-identity -p codesigning 2>/dev/null | grep -qF "\"${SIGN_IDENTITY}\""; then
    echo "Signing ${APP_BUNDLE} with \"${SIGN_IDENTITY}\"..."
    codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
else
    echo "Signing ${APP_BUNDLE} (ad-hoc)..."
    codesign --force --deep --sign - "${APP_BUNDLE}"
    echo "Note: an ad-hoc signature changes with every build, so macOS asks for Accessibility again."
    echo "      Run ./scripts/create-signing-cert.sh once to keep the permission across rebuilds."
fi

echo "Done! App bundle ready at: $(pwd)/${APP_BUNDLE}"
echo "To run:     open \"$(pwd)/${APP_BUNDLE}\""
echo "To install: cp -R \"$(pwd)/${APP_BUNDLE}\" /Applications/"
