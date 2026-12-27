#!/bin/bash
# Records the README demo in the simulator, with drawn footage in place of the goggles.
# Needs Xcode and ffmpeg.
#
#   design/mockup.sh                   writes .github/assets/demo.gif
#   design/mockup.sh out.gif out.mp4   writes other files; the video is optional
#   DEVICE="iPhone 17" design/mockup.sh
set -euo pipefail
cd "$(dirname "$0")/.."

gif=${1:-.github/assets/demo.gif}
video=${2:-}
device=${DEVICE:-iPhone 18 Pro}
app=com.tfourj.iFlyView.mockup
build=${TMPDIR:-/tmp}/iflyview-mockup
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
command -v ffmpeg >/dev/null || { echo "ffmpeg is missing: brew install ffmpeg" >&2; exit 1; }
mkdir -p "$build"

now() { python3 -c 'import time; print(time.time())'; }

id=$(xcrun simctl list devices available | grep -F "    $device (" | head -1 | grep -oE '[0-9A-F-]{36}') ||
    { echo "No simulator named $device" >&2; exit 1; }
recorder=
finish() {
    [ -z "$recorder" ] || kill -INT "$recorder" 2>/dev/null || true
    xcrun simctl uninstall "$id" "$app" 2>/dev/null || true
}
trap finish EXIT

echo "Building"
xcodebuild -quiet -project iFlyView.xcodeproj -scheme iFlyView -destination "id=$id" -derivedDataPath "$build/dd" \
    PRODUCT_BUNDLE_IDENTIFIER="$app" SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG MOCKUP' build
xcrun simctl bootstatus "$id" -b >/dev/null
xcrun simctl install "$id" "$build/dd/Build/Products/Debug-iphonesimulator/iFlyView.app"

# The first launch after an install stutters, so it is not the one recorded.
echo "Warming up"
xcrun simctl launch "$id" "$app" -screenOrientation landscape >/dev/null
log="$(xcrun simctl get_app_container "$id" "$app" data)/Library/Caches/iFlyView.log"
wait_for_video() {
    for _ in $(seq 150); do
        grep -qs "Mock live" "$log" && return
        sleep 0.2
    done
    echo "The app did not start its mock connection" >&2
    exit 1
}
wait_for_video
sleep 3
xcrun simctl terminate "$id" "$app"
rm -f "$log"
sleep 1

echo "Recording"
xcrun simctl io "$id" recordVideo --codec h264 --force "$build/raw.mp4" 2>"$build/recorder.txt" &
recorder=$!
until grep -q "Recording started" "$build/recorder.txt"; do
    kill -0 "$recorder" 2>/dev/null || { cat "$build/recorder.txt" >&2; exit 1; }
    sleep 0.05
done
started=$(now)
xcrun simctl launch "$id" "$app" -screenOrientation landscape >/dev/null
wait_for_video
sleep 6
kill -INT "$recorder"
wait "$recorder" || true
recorder=

# Begins as the status text appears, so neither the launch nor the simulator's home screen is in it.
from=$(python3 - "$log" "$started" <<'PY'
import sys
from datetime import datetime
line = next(l for l in open(sys.argv[1]) if "Mock connecting" in l)
print(datetime.strptime(line[:23], "%Y-%m-%d %H:%M:%S.%f").timestamp() - float(sys.argv[2]) - 1.9)
PY
)

echo "Converting"
# The simulator records upright, so the picture is turned.
ffmpeg -v error -y -ss "$from" -t 8.4 -i "$build/raw.mp4" -vf "transpose=2,scale=1280:-2,fps=60" \
    -c:v libx264 -crf 18 -pix_fmt yuv420p -movflags +faststart -map_metadata -1 -an "$build/demo.mp4"
colors="split[a][b];[a]palettegen=max_colors=256[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle"
ffmpeg -v error -y -i "$build/demo.mp4" -vf "fps=25,scale=800:-2:flags=lanczos,$colors" -loop 0 "$gif"
[ -z "$video" ] || cp "$build/demo.mp4" "$video"
echo "Wrote $gif${video:+ and $video}"
