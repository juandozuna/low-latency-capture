# Architecture

Goal: show and play an HDMI capture card with the least delay the hardware allows.

## Rules

1. Modules depend on `CaptureContracts` (and `LLCCore` / `CoreBridge` where listed in `Package.swift`), never on each other. `App/` composes them.
2. Video is never queued. One slot, newest frame wins, a replaced frame counts as dropped.
3. Real-time threads (Core Audio IOProc, `LLC` functions marked RT) do not allocate, lock, log, call Objective-C or use Swift async.
4. Never play undecoded Dolby or DTS data as PCM. Mute first, explain after.
5. No EDID write without two matching reads, a saved and re-read backup, a validated image, a re-check right before writing, and a read-back after.
6. Never send SET requests to USB controls we do not understand. For `eba4:7588` the app is read-only.
7. Say what is unknown. "No picture" can mean no signal or HDCP, and the app cannot tell which.

## Hardware facts, read on 2026-12-26

| | eba4:7588 "USB3.0 HD Video Capture" |
|---|---|
| Link | 480 Mb/s, bcdUSB 2.00 |
| Wire | MJPEG only: 1920x1080 and 1280x720, each at 60 and 30 fps |
| AVFoundation | the same modes, delivered as `420v` |
| AVFoundation uniqueID | `0x1130000eba47588` = location ID, vendor ID, product ID in hex |
| Audio | USB Audio 1.0, 2 channels, 16-bit, 48 kHz, separate Core Audio device "USB3.0 HD Audio Capture", with a feature unit |
| Processing unit controls | none |
| HID interface | none |
| Extension unit | ID 2, GUID 46394292-0cd0-4ae3-8783-3133f9eaaa3b, 10 controls, meaning unknown |

macOS decodes MJPEG in its own camera service, so apps only see `420v`. The USB configuration descriptor can be read without opening the device
(`IOUSBDeviceInterface.GetConfigurationDescriptorPtr`), even while another app uses the card.

macOS 27 lists AC-3 (`ac-3`) and E-AC-3 (`ec-3`) decoders and creates converters to 6-channel float. TrueHD and DTS are not listed.

## Known EDID write methods

- MS2109 (`534d:2109`): 2 KB EEPROM through the chip's HID interface, using only mask-ROM commands. The ROM ignores an image with a wrong trailer and falls back to defaults.
- MS2130 (`345f:2130`): EDID lives inside the SPI flash firmware. A bad write can brick the card. Off by default.
- References: github.com/BertoldVdb/ms-tools (MIT), github.com/probonopd/ms21xx-edid (BSD-2-Clause).
