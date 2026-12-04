#!/bin/zsh
# Builds a Developer ID–signed Squish.app into dist/, then notarizes it and wraps it in a
# signed, notarized, stapled DMG via DMKit's release-app.sh.
set -euo pipefail

ROOT="${0:A:h:h}"
DIST="$ROOT/dist"
ARCHIVE="$DIST/Squish.xcarchive"

cd "$ROOT"
rm -rf "$ARCHIVE" "$DIST/Squish.app"
mkdir -p "$DIST"

print -P "%B==> Archiving Squish (Release)%b"
xcodebuild archive -project Squish.xcodeproj -scheme Squish -configuration Release \
    -destination "generic/platform=macOS" -archivePath "$ARCHIVE" \
    -allowProvisioningUpdates -quiet

print -P "%B==> Exporting with Developer ID%b"
xcodebuild -exportArchive -archivePath "$ARCHIVE" \
    -exportOptionsPlist "$ROOT/scripts/ExportOptions.plist" -exportPath "$DIST" \
    -allowProvisioningUpdates -quiet

"$ROOT/../DMKit/tools/release-app.sh" "$DIST/Squish.app" "$DIST"
