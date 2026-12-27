#!/bin/bash
# Archives the next TestFlight build as version 100.0.0 and shows it in Xcode's Organizer.
# About shows the version from Version.xcconfig instead.
set -euo pipefail
cd "$(dirname "$0")/.."

# The last build number archived on this Mac. Not in git.
counter=.testflight-build
last=1
if [ -f "$counter" ]; then last="$(cat "$counter")"; fi
if ! [[ "$last" =~ ^[1-9][0-9]*$ ]]; then
    echo "$counter should hold the last build number, but holds: $last" >&2
    exit 1
fi
build=$((last + 1))

version="$(sed -n 's/^APP_VERSION = //p' Version.xcconfig)"
if ! [[ "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]]; then
    echo "Version.xcconfig has no valid APP_VERSION" >&2
    exit 1
fi

if ! xcodebuild -version > /dev/null 2>&1; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

archive="$HOME/Library/Developer/Xcode/Archives/$(date +%Y-%m-%d)/iFlyView 100.0.0 ($build) $(date +%H.%M.%S).xcarchive"
xcodebuild archive \
    -project iFlyView.xcodeproj \
    -scheme iFlyView \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    -archivePath "$archive" \
    -allowProvisioningUpdates \
    -quiet \
    ARCHS=arm64 \
    APP_VERSION=100.0.0 \
    APP_BUILD="$build" \
    DISPLAY_VERSION="$version"

echo "$build" > "$counter"
echo "Archived 100.0.0 ($build), shown as v$version"
open "$archive"
