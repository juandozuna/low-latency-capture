<img src="assets/icon.svg" width="64" height="64" alt="">

# Low Latency Capture

Use a Mac as a game monitor for HDMI capture cards (USB and NDI).

## Build

    xcodegen generate
    xcodebuild -scheme LowLatencyCapture -destination 'platform=macOS' build

Modules can be built alone: `swift build --target VideoPipeline`.

## Layout

- `Core/`: portable C++20 core with a C ABI. No Apple frameworks.
- `Sources/CaptureContracts/`: shared types and protocols. Every module depends on it, modules do not depend on each other.
- `Sources/*`: one module per concern.
- `App/`: composition of the modules into the macOS app.
