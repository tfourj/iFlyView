#!/bin/bash
# Builds an unsigned IPA into build/.
#
#   scripts/build_ipa.sh           builds the files as they are
#   scripts/build_ipa.sh v1.0.0    builds that tag, whatever is checked out
set -euo pipefail
cd "$(dirname "$0")/.."

root="$PWD"
source="$root"
tag="${1:-}"
work="$(mktemp -d)"
trap 'rm -rf "$work"; git -C "$root" worktree prune' EXIT

if [ -n "$tag" ]; then
    source="$work/source"
    git worktree add --quiet --detach "$source" "refs/tags/$tag"
else
    tag="$(git tag --points-at HEAD --list 'v*' | sort -V | tail -n 1)"
fi

# A tag sets the version. Other builds use Version.xcconfig and have the commit in the file name.
if [ -n "$tag" ]; then
    name="$tag"
    version="${tag#v}"
else
    version="$(sed -n 's/^APP_VERSION = //p' Version.xcconfig)"
    name="v$version-$(git rev-parse --short=7 HEAD)"
fi
if ! [[ "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]]; then
    echo "$version is not a valid app version" >&2
    exit 1
fi

if ! xcodebuild -version > /dev/null 2>&1; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

xcodebuild build \
    -project "$source/iFlyView.xcodeproj" \
    -scheme iFlyView \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$work/DerivedData" \
    -quiet \
    ARCHS=arm64 \
    CODE_SIGNING_ALLOWED=NO \
    APP_VERSION="$version"

ipa="$root/build/iFlyView-$name.ipa"
mkdir -p "$root/build" "$work/Payload"
ditto "$work/DerivedData/Build/Products/Release-iphoneos/iFlyView.app" "$work/Payload/iFlyView.app"
rm -f "$ipa"
(cd "$work" && zip -qry "$ipa" Payload)
echo "Created $ipa"
