# Building iFlyView

1. Open `iFlyView.xcodeproj` in Xcode 27.3 or later.
2. Pick your team and bundle ID under Signing & Capabilities. No special entitlement is needed.
3. Run it on an iPhone or iPad. The simulator can't connect to the goggles.

The goggles take up the phone's only port, so turn on Connect via Network in Xcode's Devices window if you want logs.

If you re-sign the app, keep `UISupportedExternalAccessoryProtocols` in Info.plist. Without it iOS hides the goggles.

The version and build number are set in `Version.xcconfig`. TestFlight builds use version 100.0.0, and About shows
`DISPLAY_VERSION` and `DISPLAY_BUILD` instead.

## How it works

The goggles show up as an External Accessory with the protocol `com.dji.logiclink`. The app registers the way DJI Fly
does and keeps answering the goggles' identity and heartbeat requests. The goggles then send H.264, which goes straight
to `AVSampleBufferDisplayLayer`, or through VideoToolbox first if that is chosen in Settings > Advanced.

Over Wi-Fi (experimental) the goggles send the same kind of video from `192.168.2.1`, UDP port 9003, as numbered packets
that the app acknowledges. This video has no keyframes, which iOS needs to start, so the app makes a gray one and the
picture fills in within about a second. In the simulator the app connects to `127.0.0.1` instead.

In `iFlyView/`:

- `App/`: app start, screen orientation and version
  - `AppLog.swift`: the log file shared from About
- `Goggles/`: the USB and Wi-Fi connections
  - `GogglesLink.swift`: accessory session and registration
  - `WifiWorker.swift`, `WifiTransport.swift`: Wi-Fi session and its packets
  - `Protocol.swift`: packets and video frames
  - `MockFeed.swift`: drawn video in place of the goggles, only in mockup builds
- `Video/`: what happens to the stream
  - `VideoSink.swift`, `Recorder.swift`: playback and recording
  - `FrameDecoder.swift`, `VideoSettings.swift`: VideoToolbox decoder and the Advanced options
  - `StartPicture.swift`: made-up keyframe for Wi-Fi video
  - `PictureInPicture.swift`: floating video window, which keeps the session open in the background
  - `VideoStats.swift`: numbers for Stats for Nerds
- `UI/`: home screen, viewer and settings
  - `VideoView.swift`, `GogglesOutline.swift`: video layer and how it grows out of the goggles outline
  - `StatsOverlay.swift`: Stats for Nerds
- `Resources/`: app icon, assets and privacy manifest

The app icon is `iFlyView/Resources/AppIcon.icon`; open it in Icon Composer to edit it. Its outline, the one on the home
screen and `GogglesOutline.swift` are written by `design/gen.py`.

`design/mockup.sh` records the README demo in the simulator. It needs `ffmpeg`. To get a video as well:

```bash
design/mockup.sh .github/assets/demo.gif demo.mp4
```

## Testing Wi-Fi

1. In the goggles' menu, turn on sharing the live view to a mobile device over Wi-Fi.
2. Join the goggles' Wi-Fi in iOS Settings and close DJI Fly.
3. In iFlyView, choose Settings > Advanced > Connection > Wi-Fi and allow access to the local network.

## Troubleshooting

Long-press the home screen to see the link status. Settings > About > Save Logs shares a text file with more detail.

| Status | Try |
|---|---|
| No accessory | Use a cable that carries data, and check that it works with DJI Fly |
| Session refused | Close DJI Fly and plug the cable in again |
| Session open, registering | Plug the cable in again. If it stays there, the goggles' firmware may expect a newer app version than the one in `Protocol.swift` |
| Looking for goggles on Wi-Fi | Check that the phone is on the goggles' Wi-Fi and that Local Network is on for iFlyView in iOS Settings |
| Registered, no video yet | Check that an air unit is linked and the goggles show a picture |
