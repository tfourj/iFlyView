# Building iFlyView

1. Open `iFlyView.xcodeproj` in Xcode 27.3 or later.
2. Pick your team under Signing & Capabilities for both targets, and set your bundle ID as `APP_BUNDLE_ID` in the
   project's build settings. Hotspot Configuration, used to join the goggles' Wi-Fi, needs a paid developer account.
   Without it, remove `iFlyView.entitlements` from the build settings and the app shows the password to join by hand.
3. Run it on an iPhone or iPad. The simulator can't connect to the goggles.

The goggles take up the phone's only port, so turn on Connect via Network in Xcode's Devices window if you want logs.

If you re-sign the app, keep `UISupportedExternalAccessoryProtocols` in Info.plist. Without it iOS hides the goggles.

The version is set in `Version.xcconfig`. About adds the commit to it unless a `v*` tag points at that commit.

`scripts/testflight.sh` archives the next TestFlight build and opens it in Xcode's Organizer, ready to distribute. These
builds use version 100.0.0, and About shows the version from `Version.xcconfig` instead. The last build number is kept in
`.testflight-build`, which is not in git.

`scripts/build_ipa.sh` builds an unsigned IPA into `build/`. Add a tag, like `scripts/build_ipa.sh v1.0.0`, to build that
release. GitHub Actions does the same for `v*` tags, merged pull requests and manual runs, with the IPA in the run's
artifacts.

## How it works

The goggles show up as an External Accessory with the protocol `com.dji.logiclink`. The app also tries DJI Fly's other
protocols, for goggles that don't offer that one or don't answer on it. It registers the way DJI Fly does and keeps
answering the goggles' identity and heartbeat requests. The goggles then send H.264, which goes straight to
`AVSampleBufferDisplayLayer`, or through VideoToolbox first if that is chosen in Settings > Advanced.

Over Wi-Fi (experimental) the goggles send the same kind of video from `192.168.2.1`, UDP port 9003, as numbered packets
that the app acknowledges. This video has no keyframes, which iOS needs to start, so the app makes a gray one and the
picture fills in within about a second. The goggles give out their Wi-Fi name and password over Bluetooth, once the
phone is approved. In the simulator the app connects to `127.0.0.1` instead.

Stream mode (experimental) goes the other way over USB: the app cuts H.264 into DJI messages and sends them to the iFlyView
mod on the goggles, which needs tinkerglass. Each session starts with small messages and switches to larger ones once the
mod says that one got through. Bitrates above 12 Mbit/s are only used with those.
Videos go out with up to 60 pictures a second, or 100 if the mod says that the goggles show as many (Goggles 3). For a video, the phone plays the file as well, for the sound, and its clock
says when each picture goes out. The phone's screen comes from the `ScreenShare` broadcast extension. It encodes the
pictures, because iOS doesn't let apps do that in the background, and hands them to the app over `127.0.0.1`. The app plays
silence meanwhile, so that iOS keeps it running.

In `iFlyView/`:

- `App/`: app start, screen orientation and version
  - `AppLog.swift`: the log file shared from About
- `Goggles/`: the USB and Wi-Fi connections
  - `GogglesLink.swift`: accessory session and registration
  - `WifiWorker.swift`, `WifiTransport.swift`: Wi-Fi session and its packets
  - `WifiSettings.swift`: the Wi-Fi tuning options
  - `ConnectHelper.swift`, `Pairing.swift`: finds goggles over Bluetooth, gets their Wi-Fi password and joins
  - `StallMonitor.swift`: finds out why Wi-Fi video paused
  - `Protocol.swift`: packets and video frames
  - `GogglesDisplay.swift`: connection to the goggles' display through the iFlyView mod
  - `GogglesRelay.swift`, `PlayerMessages.swift`: its messages
  - `GogglesMod.swift`: finds out whether the mod runs
  - `CableTest.swift`: speed test of the USB connection
  - `ScreenShare.swift`: passes the phone's screen from the extension on to the goggles
  - `MockFeed.swift`: drawn video in place of the goggles, only in mockup builds
- `Video/`: what happens to the stream
  - `VideoSink.swift`, `Recorder.swift`: playback and recording
  - `FrameDecoder.swift`, `VideoSettings.swift`: VideoToolbox decoder and the Advanced options
  - `StartPicture.swift`: made-up keyframe for Wi-Fi video
  - `StatusPicture.swift`: Not Connected as a video frame, for Picture in Picture
  - `PictureInPicture.swift`: floating video window, which keeps the session open in the background
  - `VideoStats.swift`: numbers for Stats for Nerds
  - `GogglesPlayer.swift`, `PlaybackAudio.swift`: plays a video on the goggles, with the sound on the phone
  - `PickedMovie.swift`: gets the chosen video from Photos, slow motion at full speed
  - `VideoFileReader.swift`: a video file as 1080p pictures
  - `PicturePreview.swift`: shows those on the phone for videos above 60 fps, which are too much to decode twice
  - `SilentAudio.swift`: keeps the app running while the screen is shared
- `UI/`: home screen, viewer and settings
  - `VideoView.swift`, `GogglesOutline.swift`: video layer and how it grows out of the goggles outline
  - `ConnectCard.swift`: steps of the connect helper
  - `PlayerScreen.swift`: controls of a playback
  - `StreamControls.swift`, `StreamSettings.swift`: Stream mode on the home screen and in Advanced
  - `StatsOverlay.swift`: Stats for Nerds
- `Resources/`: app icon, assets and privacy manifest

`ScreenShare/` is the broadcast extension: `SampleHandler.swift` gets the screen from iOS, `ScreenFitter.swift` turns and
scales it and `ScreenSender.swift` sends it to the app. `Shared/` is in both: the H.264 encoder and the messages between
them.

The app icon is `iFlyView/Resources/AppIcon.icon`; open it in Icon Composer to edit it. Its outline, the one on the home
screen and `GogglesOutline.swift` are written by `design/gen.py`.

`design/mockup.sh` records the README demo in the simulator. It needs `ffmpeg`. To get a video as well:

```bash
design/mockup.sh .github/assets/demo.gif demo.mp4
```

## Testing Wi-Fi

1. Turn on the goggles and close DJI Fly.
2. In iFlyView, choose Settings > Connection > Wi-Fi and allow Bluetooth and the local network.
3. Tap Connect when the goggles show up, and hold their power button for 2 seconds. They only ask once per phone.
4. To tune the connection, turn on Stats for Nerds and change Wi-Fi Tuning in Settings > Advanced while watching.

## Troubleshooting

Long-press the home screen to see the link status. Settings > About > Save Logs shares a text file with more detail.

| Status | Try |
|---|---|
| No accessory | Use a cable that carries data, and check that it works with DJI Fly |
| Accessory without a protocol | Set Settings > Advanced > USB Protocol to Automatic |
| Session refused | Close DJI Fly and plug the cable in again |
| Session open, registering | Plug the cable in again. If it stays there, the goggles' firmware may expect a newer app version than the one in `Protocol.swift` |
| The goggles' Wi-Fi is off | Turn on sharing the live view to a mobile device in the goggles' menu |
| Looking for goggles on Wi-Fi | Check that the phone is on the goggles' Wi-Fi and that Local Network is on for iFlyView in iOS Settings |
| The phone goes back to another Wi-Fi | iOS prefers networks with internet. Turn off Auto-Join for that network in iOS Settings > Wi-Fi |
| Poor or uneven Wi-Fi video | The goggles lower the quality on a weak link. Move closer to them. Saved logs show Mbps every 10 seconds and the cause of each stall |
| Registered, no video yet | Check that an air unit is linked and the goggles show a picture |
