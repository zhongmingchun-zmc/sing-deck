#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
WORK="$(mktemp -d /tmp/singdeck-dns-geo.XXXXXX)"
OUTPUT="$WORK/generated"
SING_BOX="${SING_BOX:-$HOME/.local/bin/sing-box}"
APP_BUNDLE="${APP_BUNDLE:-/tmp/SingDeckBuild/Build/Products/Debug/SingDeck.app}"

if [ ! -x "$SING_BOX" ]; then
    echo "sing-box executable not found: $SING_BOX" >&2
    exit 2
fi

xcrun swiftc \
    -swift-version 5 \
    -module-cache-path "$WORK/module-cache" \
    -o "$WORK/dns-geo-harness" \
    "$ROOT/SingDeck/Core/Models/GeoResource.swift" \
    "$ROOT/SingDeck/Core/Models/DNSOverrideSettings.swift" \
    "$ROOT/SingDeck/Core/Errors/GeoResourceError.swift" \
    "$ROOT/SingDeck/Core/Errors/DNSOverrideError.swift" \
    "$ROOT/SingDeck/Infrastructure/Config/DNSServerURIParser.swift" \
    "$ROOT/SingDeck/Infrastructure/Config/GeoResourceBinder.swift" \
    "$ROOT/SingDeck/Infrastructure/Config/IPCIDRValidator.swift" \
    "$ROOT/SingDeck/Infrastructure/Config/DNSConfigurationBuilder.swift" \
    "$ROOT/Scripts/macos/dns-geo-tests/main.swift"

"$WORK/dns-geo-harness" "$ROOT" "$OUTPUT"

for fixture in "$OUTPUT"/*.generated.json; do
    "$SING_BOX" check -c "$fixture" -D "$WORK" --disable-color
    echo "CHECK $fixture"
done

if [ -d "$APP_BUNDLE" ]; then
    xcrun swiftc \
        -swift-version 5 \
        -module-cache-path "$WORK/module-cache" \
        -o "$WORK/geo-install-smoke" \
        "$ROOT/SingDeck/Core/Models/GeoResource.swift" \
        "$ROOT/SingDeck/Core/Errors/GeoResourceError.swift" \
        "$ROOT/SingDeck/Core/Errors/SingBoxError.swift" \
        "$ROOT/SingDeck/Core/Protocols/GeoResourceProviding.swift" \
        "$ROOT/SingDeck/Infrastructure/Storage/FileStorage.swift" \
        "$ROOT/SingDeck/Infrastructure/Geo/GeoResourceManifestStore.swift" \
        "$ROOT/SingDeck/Infrastructure/Geo/GeoResourceDownloader.swift" \
        "$ROOT/SingDeck/Services/GeoResourceService.swift" \
        "$ROOT/Scripts/macos/dns-geo-tests/GeoInstallSmoke.swift"
    "$WORK/geo-install-smoke" "$APP_BUNDLE"
else
    echo "SKIP  geo-install-smoke (app bundle not found: $APP_BUNDLE)"
fi

echo "Artifacts: $OUTPUT"
