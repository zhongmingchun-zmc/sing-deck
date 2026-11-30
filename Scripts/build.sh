#!/usr/bin/env bash
#
# Reproducible SingDeck build baseline.
#
# Usage:
#   Scripts/build.sh [debug|release]
#
# Optional environment variables:
#   SINGDECK_DERIVED_DATA  DerivedData path (default: /tmp/SingDeckBuild)
#   SINGDECK_BUILD_LOG     Build log path (default: $TMPDIR/singdeck-<config>.log)
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

case "${1:-debug}" in
    debug|Debug)
        CONFIGURATION="Debug"
        CONFIG_SLUG="debug"
        ;;
    release|Release)
        CONFIGURATION="Release"
        CONFIG_SLUG="release"
        ;;
    *)
        echo "Usage: $0 [debug|release]" >&2
        exit 2
        ;;
esac

DERIVED_DATA="${SINGDECK_DERIVED_DATA:-/tmp/SingDeckBuild}"
LOG_FILE="${SINGDECK_BUILD_LOG:-${TMPDIR:-/tmp}/singdeck-${CONFIG_SLUG}.log}"
ARCH="${SINGDECK_ARCH:-$(uname -m)}"
DESTINATION="platform=macOS,arch=${ARCH}"

if ! command -v xcodebuild >/dev/null 2>&1; then
    echo "xcodebuild not found. Install Xcode and select it with xcode-select." >&2
    exit 2
fi

cd "$ROOT"

{
    echo "== SingDeck build baseline =="
    echo "Repository: $ROOT"
    echo "Configuration: $CONFIGURATION"
    echo "Destination: $DESTINATION"
    echo "DerivedData: $DERIVED_DATA"
    echo
    echo "== Toolchain =="
    xcodebuild -version
    swift --version
    sw_vers
    echo
    echo "== Build =="
} >"$LOG_FILE" 2>&1

set +e
xcodebuild \
    -project "$ROOT/SingDeck.xcodeproj" \
    -scheme SingDeck \
    -configuration "$CONFIGURATION" \
    -destination "$DESTINATION" \
    -derivedDataPath "$DERIVED_DATA" \
    CODE_SIGNING_ALLOWED=NO \
    build >>"$LOG_FILE" 2>&1
BUILD_STATUS=$?
set -e

tail -n 20 "$LOG_FILE"

ERROR_COUNT="$(grep -c "error:" "$LOG_FILE" || true)"
WARNING_COUNT="$(grep -c "warning:" "$LOG_FILE" || true)"

echo
echo "Log: $LOG_FILE"
echo "Result: $([ "$BUILD_STATUS" -eq 0 ] && echo SUCCEEDED || echo FAILED)"
echo "Errors: $ERROR_COUNT"
echo "Warnings: $WARNING_COUNT"

if [ "$BUILD_STATUS" -ne 0 ]; then
    exit "$BUILD_STATUS"
fi
