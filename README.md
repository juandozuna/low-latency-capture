<img src="site/img/icon.png" width="72" height="72" alt="">

# Low Latency Capture

Use a Mac as a game monitor for HDMI capture cards.

**[Website and download](https://juandozuna.github.io/low-latency-capture/)** · [Releases](https://github.com/juandozuna/low-latency-capture/releases)

This is a beta. It has been tested on one USB card (`eba4:7588`), an M4 Max and macOS 27.

## What it does

- Shows the newest frame as soon as it arrives. Frames are never queued.
- Finds and plays the card's own HDMI sound: stereo, 5.1, 7.1, and Dolby Digital when the card passes it unchanged.
- Scaling, crop, aspect, colour range and picture controls, saved per card.
- Shows the card's real USB speed and wire format.
- Builds, checks and exports EDIDs. Writes them to MS2109 cards, and experimentally to MS2130 cards.

> [!WARNING]
> EDID writing has never been tried on a real card. MS2130 writing erases the card's whole firmware and can permanently break it. It is off by default.

## Build

Needs Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

    xcodegen generate
    xcodebuild -scheme LowLatencyCapture -destination 'platform=macOS' build
    swift test

`scripts/release.sh` makes the disk image. NDI® sources need the NDI SDK, see [docs/NDI.md](docs/NDI.md).

## Layout

- `Core/`: portable C++20 core with a C ABI, ready for a Windows version.
- `Sources/CaptureContracts/`: shared types. Modules depend on it, not on each other.
- `Sources/*`: one module per concern. `App/` puts them together.
- `site/`: the website.

Rules and hardware notes are in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Licence

[MIT](LICENSE). Third-party notices are in [App/Licenses.txt](App/Licenses.txt).
NDI® is a registered trademark of Vizrt NDI AB, <https://ndi.video/>.
