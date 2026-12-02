#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="MacQoL"
BUILD_DIR=".build/release"
APP_BUNDLE="dist/${APP_NAME}.app"

echo "Building ${APP_NAME} (release)..."
swift build -c release

echo "Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

cp "${BUILD_DIR}/${APP_NAME}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"

echo "Signing ${APP_BUNDLE} (ad-hoc)..."
codesign --force --deep --sign - "${APP_BUNDLE}"

echo "Done! App bundle ready at: $(pwd)/${APP_BUNDLE}"
echo "To run:     open \"$(pwd)/${APP_BUNDLE}\""
echo "To install: cp -R \"$(pwd)/${APP_BUNDLE}\" /Applications/"
