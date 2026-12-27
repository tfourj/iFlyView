#!/bin/sh
# Build phase: writes the commit to the app's Info.plist, and whether a v* tag points at it.
set -e

plist="$TARGET_BUILD_DIR/$INFOPLIST_PATH"
commit="$(git -C "$PROJECT_DIR" rev-parse --short=7 HEAD 2>/dev/null || true)"
final=false
if [ -n "$(git -C "$PROJECT_DIR" tag --points-at HEAD --list 'v*' 2>/dev/null || true)" ]; then
    final=true
fi

set_value() {
    /usr/libexec/PlistBuddy -c "Delete :$1" "$plist" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Add :$1 $2 $3" "$plist"
}

set_value GIT_COMMIT_ID string "$commit"
set_value APP_FINAL bool "$final"
touch "$SCRIPT_OUTPUT_FILE_0"
