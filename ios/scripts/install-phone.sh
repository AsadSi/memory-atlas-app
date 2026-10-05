#!/bin/sh
# Build Memory Atlas and install it on the iPhone plugged into this Mac.
# Signing uses the development profile made through the App Store Connect API (see "iPhone app" in README.md).
set -eu
cd "$(dirname "$0")/.."
DEVICE=${DEVICE:-$(xcrun devicectl list devices 2>/dev/null | awk '/available \(paired\)/ && /iPhone/ {for(i=1;i<=NF;i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) print $i; exit}')}
[ -n "$DEVICE" ] || { echo "No paired iPhone found. Plug it in and unlock it." >&2; exit 1; }
PROFILES="$HOME/Library/MobileDevice/Provisioning Profiles"
FILE=$(grep -l "Memory Atlas Development" "$PROFILES"/*.mobileprovision | head -1)
[ -n "$FILE" ] || { echo "No Memory Atlas development profile installed." >&2; exit 1; }
PROFILE=$(basename "$FILE" .mobileprovision)
# The certificate inside the profile decides which keychain identity signs.
IDENTITY=$(security cms -D -i "$FILE" | plutil -extract DeveloperCertificates.0 raw -o - - | base64 -d | shasum | cut -d' ' -f1 | tr a-f A-F)
xcodegen generate >/dev/null
xcodebuild build -project MemoryAtlas.xcodeproj -scheme MemoryAtlas -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath build -quiet \
  CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=YOURTEAMID PROVISIONING_PROFILE_SPECIFIER="$PROFILE" CODE_SIGN_IDENTITY="$IDENTITY"
xcrun devicectl device install app --device "$DEVICE" build/Build/Products/Debug-iphoneos/MemoryAtlas.app >/dev/null
xcrun devicectl device process launch --device "$DEVICE" com.example.MemoryAtlas >/dev/null
echo "Installed and launched on $DEVICE."
