#!/bin/zsh
# Raises the build number, builds a Developer ID–signed Squish.app into dist/, notarizes it
# and wraps it in a signed, notarized, stapled DMG via DMKit's release-app.sh, then tags
# the release commit v<version> locally. Never pushes.
set -euo pipefail

ROOT="${0:A:h:h}"
DIST="$ROOT/dist"
ARCHIVE="$DIST/Squish.xcarchive"
PBXPROJ="Squish.xcodeproj/project.pbxproj"

cd "$ROOT"

step() { print -P "%B==> $1%b" }

# The version and build number live only in the project file (both configurations).
VERSION="$(sed -n 's/^[[:space:]]*MARKETING_VERSION = \([^;]*\);/\1/p' "$PBXPROJ" | sort -u)"
BUILD="$(sed -n 's/^[[:space:]]*CURRENT_PROJECT_VERSION = \([0-9]*\);/\1/p' "$PBXPROJ" | sort -u)"
[[ "$VERSION" == <->.<->.<-> ]] || { echo "MARKETING_VERSION must be one X.Y.Z value (found: ${VERSION//$'\n'/, })." >&2; exit 65; }
[[ "$BUILD" == <-> ]] || { echo "CURRENT_PROJECT_VERSION must be one integer (found: ${BUILD//$'\n'/, })." >&2; exit 65; }
TAG="v$VERSION"

if [[ -n "$(git status --porcelain)" ]]; then
    echo "The working tree has uncommitted changes. Commit or stash them first." >&2
    exit 65
fi
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    echo "Tag $TAG already exists. Raise MARKETING_VERSION before releasing again." >&2
    exit 65
fi

NEXT=$((BUILD + 1))
step "Build $NEXT ($VERSION)"
sed -i '' "s/CURRENT_PROJECT_VERSION = $BUILD;/CURRENT_PROJECT_VERSION = $NEXT;/" "$PBXPROJ"
git add "$PBXPROJ"
git commit -q -m "Build $NEXT ($VERSION)" -m "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"

rm -rf "$ARCHIVE" "$DIST/Squish.app"
mkdir -p "$DIST"

step "Archiving Squish (Release)"
xcodebuild archive -project Squish.xcodeproj -scheme Squish -configuration Release \
    -destination "generic/platform=macOS" -archivePath "$ARCHIVE" \
    -allowProvisioningUpdates -quiet

step "Exporting with Developer ID"
xcodebuild -exportArchive -archivePath "$ARCHIVE" \
    -exportOptionsPlist "$ROOT/scripts/ExportOptions.plist" -exportPath "$DIST" \
    -allowProvisioningUpdates -quiet

"$ROOT/../DMKit/tools/release-app.sh" "$DIST/Squish.app" "$DIST"

git tag -a "$TAG" -m "Squish $VERSION (build $NEXT)"
step "Tagged $TAG (local only)"
