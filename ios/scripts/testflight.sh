#!/bin/sh
# Build Memory Atlas and upload it to TestFlight; it shows up in the TestFlight app a few minutes later.
# Signing and the upload use an App Store Connect API key (see "iPhone app" in README.md).
# ASC_ENV is a shell file that sets ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH.
set -eu
cd "$(dirname "$0")/.."
: "${TEAM_ID:?Set TEAM_ID to your Apple developer team ID}"
BUNDLE_ID=${BUNDLE_ID:-com.example.MemoryAtlas}
. "${ASC_ENV:-$HOME/.appstoreconnect/memory-atlas.env}"
AUTH="-allowProvisioningUpdates -authenticationKeyPath $ASC_KEY_PATH -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID"
mkdir -p build
cat > build/ExportOptions.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>${DESTINATION:-upload}</string>
<key>teamID</key><string>$TEAM_ID</string>
<key>signingStyle</key><string>automatic</string>
</dict></plist>
EOF
xcodegen generate >/dev/null
# Every upload needs a new build number.
xcodebuild archive -project MemoryAtlas.xcodeproj -scheme MemoryAtlas -configuration Release -destination 'generic/platform=iOS' \
  -archivePath build/MemoryAtlas.xcarchive -quiet $AUTH DEVELOPMENT_TEAM="$TEAM_ID" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" CURRENT_PROJECT_VERSION="$(date +%Y%m%d%H%M)"
xcodebuild -exportArchive -archivePath build/MemoryAtlas.xcarchive -exportOptionsPlist build/ExportOptions.plist -exportPath build/export -quiet $AUTH
echo "Done. Builds take a few minutes to process before they appear in TestFlight."
