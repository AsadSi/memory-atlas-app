#!/bin/sh
# Build Memory Atlas and install it on the iPhone plugged into this Mac.
# Signing uses your own Apple team and development profile (see "iPhone app" in README.md):
#   TEAM_ID=ABCDE12345 BUNDLE_ID=com.you.MemoryAtlas PROFILE_NAME="Memory Atlas Development" ios/scripts/install-phone.sh
set -eu
: "${TEAM_ID:?Set TEAM_ID to your Apple developer team ID}"
BUNDLE_ID=${BUNDLE_ID:-com.example.MemoryAtlas}
PROFILE_NAME=${PROFILE_NAME:-Memory Atlas Development}
cd "$(dirname "$0")/.."
DEVICE=${DEVICE:-$(xcrun devicectl list devices 2>/dev/null | awk '/available \(paired\)/ && /iPhone/ {for(i=1;i<=NF;i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) print $i; exit}')}
[ -n "$DEVICE" ] || { echo "No paired iPhone found. Plug it in and unlock it." >&2; exit 1; }
PROFILES="$HOME/Library/MobileDevice/Provisioning Profiles"
FILE=$(grep -l "$PROFILE_NAME" "$PROFILES"/*.mobileprovision | head -1)
[ -n "$FILE" ] || { echo "No provisioning profile named \"$PROFILE_NAME\" installed." >&2; exit 1; }
PROFILE=$(basename "$FILE" .mobileprovision)
# The certificate inside the profile decides which keychain identity signs.
IDENTITY=$(security cms -D -i "$FILE" | plutil -extract DeveloperCertificates.0 raw -o - - | base64 -d | shasum | cut -d' ' -f1 | tr a-f A-F)
xcodegen generate >/dev/null
xcodebuild build -project MemoryAtlas.xcodeproj -scheme MemoryAtlas -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath build -quiet \
  CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$TEAM_ID" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" PROVISIONING_PROFILE_SPECIFIER="$PROFILE" CODE_SIGN_IDENTITY="$IDENTITY"
xcrun devicectl device install app --device "$DEVICE" build/Build/Products/Debug-iphoneos/MemoryAtlas.app >/dev/null
xcrun devicectl device process launch --device "$DEVICE" "$BUNDLE_ID" >/dev/null
echo "Installed and launched on $DEVICE."
