#!/usr/bin/env bash
# Builds and runs MacQoL's tests (the files in Tests/). Xcode isn't needed, its Command Line Tools will do.
#
#   ./scripts/test.sh                    all of them, showing only what failed or was skipped
#   ./scripts/test.sh Layouts Snapping   these groups, showing every check
#
# The tests run MacQoL's real code, but with a home folder and settings of their own, so they can run while MacQoL
# does. What they draw is in .build/tests/pictures afterwards.
set -euo pipefail

cd "$(dirname "$0")/.."

PROGRAM=".build/tests/MacQoLTests"

# Only when something changed since the last time
if [[ ! -x "${PROGRAM}" || -n "$(find Sources/MacQoL Tests -newer "${PROGRAM}" -print -quit)" ]]; then
    echo "Building the tests..."
    mkdir -p "$(dirname "${PROGRAM}")"
    SOURCES=()
    for file in Sources/MacQoL/*.swift; do
        # main.swift starts the app; the tests have their own
        [[ "${file}" == */main.swift ]] || SOURCES+=("${file}")
    done
    swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx13.0" "${SOURCES[@]}" Tests/*.swift -o "${PROGRAM}"
fi

exec "${PROGRAM}" "$@"
