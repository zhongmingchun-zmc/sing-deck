#!/usr/bin/env bash
#
# Linux-sandbox verification for SingDeck.
#
# What this can do without Xcode:
#   1. Parse every Swift file (syntax only; imports are not resolved).
#   2. Type-check the Foundation-only core/infrastructure subset.
#   3. Run pure-logic smoke tests (models + system-proxy parsing).
#   4. Check Xcode project/file consistency.
#
# What this CANNOT do:
#   - Build the macOS SwiftUI/AppKit application.
#   - Type-check Combine, SwiftUI, AppKit, or URLSessionWebSocketTask code.
#   - Replace a real `xcodebuild` run on macOS.
#
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

find_swiftc() {
    if [ -n "${SWIFT_BIN:-}" ] && [ -x "$SWIFT_BIN" ]; then
        printf '%s\n' "$SWIFT_BIN"
        return 0
    fi
    for candidate in \
        "$HOME/.local/share/singdeck-toolchains/current/usr/bin/swiftc" \
        "$HOME/.local/share/singdeck-toolchains/6.0.3/usr/bin/swiftc"; do
        if [ -x "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    if command -v swiftc >/dev/null 2>&1; then
        command -v swiftc
        return 0
    fi
    for candidate in /sessions/*/toolchains/swift-*/usr/bin/swiftc; do
        if [ -x "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

SWIFTC="$(find_swiftc)" || {
    echo "Swift toolchain not found. Run Scripts/sandbox/setup-swift.sh first." >&2
    exit 2
}
export PATH="$(dirname "$SWIFTC"):$PATH"

echo "Swift: $("$SWIFTC" --version 2>&1 | head -1)"
echo "Repository: $ROOT"
echo

FAILURES=0

models=(
    SingDeck/Core/Models/AppInfo.swift
    SingDeck/Core/Models/ClashAPI.swift
    SingDeck/Core/Models/ConfigProfile.swift
    SingDeck/Core/Models/ConnectionInfo.swift
    SingDeck/Core/Models/OverrideScript.swift
    SingDeck/Core/Models/ProxyNode.swift
    SingDeck/Core/Models/SingBoxState.swift
    SingDeck/Core/Models/SystemProxy.swift
    SingDeck/Core/Models/TrafficStats.swift
)
errors=(
    SingDeck/Core/Errors/ClashAPIError.swift
    SingDeck/Core/Errors/OverrideError.swift
    SingDeck/Core/Errors/ProfileError.swift
    SingDeck/Core/Errors/SingBoxError.swift
    SingDeck/Core/Errors/SystemProxyError.swift
)
protocols=(
    SingDeck/Core/Protocols/ClashAPIClientProtocol.swift
    SingDeck/Core/Protocols/ProfileManaging.swift
)

echo "== 1. Parse all Swift files =="
parse_count=0
while IFS= read -r file; do
    parse_count=$((parse_count + 1))
    if ! output="$("$SWIFTC" -parse "$file" 2>&1)"; then
        echo "SYNTAX FAIL: $file"
        printf '%s\n' "$output"
        FAILURES=$((FAILURES + 1))
    fi
done < <(find SingDeck -name '*.swift' | sort)
echo "Parsed $parse_count Swift files."
echo

typecheck() {
    local name="$1"
    shift
    echo "== typecheck: $name =="
    if ! output="$("$SWIFTC" -typecheck -swift-version 5 "$@" 2>&1)"; then
        printf '%s\n' "$output"
        FAILURES=$((FAILURES + 1))
    else
        echo "OK"
    fi
    echo
}

echo "== 2. Type-check Linux-compatible subsets =="
typecheck "core models / errors / protocols" \
    "${models[@]}" "${errors[@]}" "${protocols[@]}"

typecheck "clash-api configuration loader" \
    "${models[@]}" "${errors[@]}" \
    SingDeck/Infrastructure/Storage/FileStorage.swift \
    SingDeck/Infrastructure/API/ClashAPIConfigurationLoader.swift

typecheck "system-proxy infrastructure" \
    "${models[@]}" \
    SingDeck/Core/Errors/SystemProxyError.swift \
    SingDeck/Infrastructure/SystemProxy/SystemProxyCommandRunner.swift \
    SingDeck/Infrastructure/SystemProxy/NetworksetupSystemProxyClient.swift \
    SingDeck/Infrastructure/SystemProxy/SystemProxyConfigurationLoader.swift

typecheck "log reader" \
    "${models[@]}" \
    SingDeck/Core/Errors/SingBoxError.swift \
    SingDeck/Infrastructure/Storage/FileStorage.swift \
    SingDeck/Infrastructure/SingBox/SingBoxLogReader.swift

typecheck "json document formatter" \
    SingDeck/Core/Utilities/JSONDocumentFormatter.swift

# Linux Foundation puts URLSession in FoundationNetworking. We type-check a
# temporary copy with the import added, so the real source stays macOS-clean.
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
{
    echo 'import FoundationNetworking'
    cat SingDeck/Infrastructure/API/SingBoxAPIClient.swift
} > "$TMP_DIR/SingBoxAPIClient.linux.swift"
typecheck "clash-api HTTP client (FoundationNetworking shim)" \
    "${models[@]}" "${errors[@]}" "${protocols[@]}" \
    "$TMP_DIR/SingBoxAPIClient.linux.swift"

echo "== 3. Pure-logic smoke tests =="
if "$SWIFTC" -swift-version 5 -o "$TMP_DIR/logic-tests" \
    SingDeck/Core/Models/ConnectionInfo.swift \
    SingDeck/Core/Models/ProxyNode.swift \
    SingDeck/Core/Models/SystemProxy.swift \
    SingDeck/Core/Errors/SystemProxyError.swift \
    SingDeck/Infrastructure/SystemProxy/SystemProxyCommandRunner.swift \
    SingDeck/Infrastructure/SystemProxy/NetworksetupSystemProxyClient.swift \
    SingDeck/Infrastructure/SystemProxy/SystemProxyConfigurationLoader.swift \
    Scripts/sandbox/logic-tests/main.swift 2>"$TMP_DIR/logic-build.log"; then
    if ! "$TMP_DIR/logic-tests"; then
        FAILURES=$((FAILURES + 1))
    fi
else
    echo "LOGIC TEST BUILD FAILED"
    cat "$TMP_DIR/logic-build.log"
    FAILURES=$((FAILURES + 1))
fi
echo

echo "== 4. Project integrity =="
if ! python3 Scripts/sandbox/check-project.py; then
    FAILURES=$((FAILURES + 1))
fi
echo

if [ "$FAILURES" -ne 0 ]; then
    echo "Sandbox verification finished with $FAILURES failure group(s)."
    echo "This is not a macOS build result; fix the reported issues and re-run."
    exit 1
fi

echo "Sandbox verification passed."
echo "Note: this does not prove the macOS app builds. Run xcodebuild on macOS for that."
