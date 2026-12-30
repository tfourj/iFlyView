<div align="center">

<img src=".github/assets/icon.svg" alt="iFlyView icon" width="140">

# iFlyView

Live view from DJI Goggles 3 and N3 on an iPhone or iPad, over USB and without DJI Fly.

</div>

<table align="center">
  <tr>
    <th><s>TestFlight</s></th>
    <th>.ipa</th>
  </tr>
  <tr>
    <td align="center">
      <a href="https://iflyview.com/testflight">
        <img src=".github/assets/testflight_badge.png" alt="Join the beta on TestFlight" width="150" height="48">
      </a>
      <br>
      <sub>Temporarily unavailable</sub>
    </td>
    <td align="center">
      <a href="https://github.com/tfourj/iFlyView/releases/latest">
        <img src=".github/assets/ipa_badge.png" alt="Download .ipa" width="150" height="48">
      </a>
    </td>
  </tr>
</table>

## App Screenshots

<p align="center">
  <img src=".github/assets/not-connected.png" alt="iFlyView with no goggles connected" width="32%">
  <img src=".github/assets/connect-helper.png" alt="Connect helper with goggles nearby" width="32%">
  <img src=".github/assets/connected.png" alt="iFlyView connected and waiting for video" width="32%">
</p>

<p align="center">
  <img src=".github/assets/settings.png" alt="iFlyView settings" width="32%">
  <img src=".github/assets/advanced.png" alt="Wi-Fi Tuning in the advanced settings" width="32%">
  <img src=".github/assets/stats.png" alt="Live video with Stats for Nerds" width="32%">
</p>

<p align="center">
  <img src=".github/assets/demo.gif" alt="Live video opening through the goggles outline" width="97%">
</p>

> [!NOTE]
> See [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md) for supported devices, connections and features.

## What It Does

- Shows the goggles' picture full screen
- Records the original H.264 stream to Photos, without re-encoding
- Locks to landscape, portrait or follows the device
- Optional VideoToolbox decoder, smooth playback and live stream stats

## Usage

1. Close DJI Fly. Only one app can use the goggles at a time.
2. Turn on the goggles and connect them to the phone with a USB-C to USB-C or Lightning to USB-C cable.
3. Open iFlyView.

Tap the screen to show the controls and settings. If it stays on "Waiting for Video", see
[docs/BUILD.md](docs/BUILD.md#troubleshooting).

## Building

Needs Xcode 27.3 and a device on iOS 18 or later. See [docs/BUILD.md](docs/BUILD.md).

## Support Project

If you like iFlyView, you can support it on [Ko-fi](https://ko-fi.com/tfourj).

## Credits

- [third-eye](https://github.com/wllm-rbnt/third-eye) by William Robinet, for the USB protocol
- [neo-control](https://github.com/paulohteix-coder/neo-control) by paulohteix-coder, for notes on DJI's Wi-Fi protocol

## License

This project is licensed under the GPLv3 - see the [License](LICENSE) file for details.

Not affiliated with DJI.

> [!NOTE]
> This app was developed using AI tools.