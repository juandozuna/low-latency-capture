import AppKit
import CaptureContracts
import Testing
@testable import StudioUI

private func mode(_ width: Int, _ height: Int, _ fps: Double, codec: WireCodec = .mjpeg) -> VideoFormat {
    VideoFormat(width: width, height: height, frameRate: fps, pixelFormat: 0x34323076, codec: codec)
}

@Suite struct FormatPickerTests {
    let formats = [mode(1280, 720, 60), mode(1920, 1080, 30), mode(1920, 1080, 60), mode(1280, 720, 30)]

    @Test func listsOnlyDeviceChoicesLargestFirst() {
        #expect(FormatPicker.resolutions(formats).map(\.height) == [1080, 720])
        #expect(FormatPicker.frameRates(formats, at: Resolution(width: 1920, height: 1080)) == [60, 30])
    }

    @Test func changingResolutionKeepsNearestRate() {
        let limited = [mode(1920, 1080, 30), mode(1920, 1080, 25), mode(1280, 720, 60)]
        let picked = FormatPicker.format(for: Resolution(width: 1920, height: 1080), in: limited, current: mode(1280, 720, 60))
        #expect(picked?.frameRate == 30)
    }

    @Test func tieGoesToTheHigherRate() {
        let two = [mode(1920, 1080, 50), mode(1920, 1080, 70)]
        let picked = FormatPicker.format(for: Resolution(width: 1920, height: 1080), in: two, current: mode(1280, 720, 60))
        #expect(picked?.frameRate == 70)
    }

    @Test func keepsTheCodecWhenItExists() {
        let both = [mode(1920, 1080, 60), mode(1920, 1080, 60, codec: .uncompressed)]
        let picked = FormatPicker.format(for: Resolution(width: 1920, height: 1080), in: both,
                                         current: mode(1280, 720, 60, codec: .uncompressed))
        #expect(picked?.codec == .uncompressed)
    }

    @Test func unknownResolutionPicksNothing() {
        #expect(FormatPicker.format(for: Resolution(width: 640, height: 480), in: formats, current: nil) == nil)
    }

    @Test func cropIsClampedAndEven() {
        var video = VideoSettings()
        video.crop = CropInsets(top: 999, bottom: -4, left: 7, right: 900)
        let result = video.choosing(mode(1280, 720, 60)).crop
        #expect(result == CropInsets(top: 180, bottom: 0, left: 6, right: 320))
    }
}

@Suite struct DeviceTextTests {
    let card = DeviceDescriptor(id: DeviceID(rawValue: "a"), kind: .usb, name: "Card", linkSpeed: 480_000_000,
                                wireFormats: [WireFormat(codec: .mjpeg, width: 1920, height: 1080, frameRates: [60])],
                                audioInputChannels: 2, edidSupport: .readOnly(reason: ""),
                                warnings: [.noAudioDevice, .compressedOnly])

    @Test func describesTheLinkAndWire() {
        #expect(DeviceText.linkSpeed(card) == "480 Mb/s (USB 2.0)")
        #expect(DeviceText.wireFormat(card) == "MJPEG")
        #expect(DeviceText.warnings(card) == ["Sends MJPEG only", "No HDMI audio input found"])
        #expect(DeviceText.stereoOnlyNote(card) != nil)
    }

    @Test func statusOnlyFollowsThePhaseForTheSelectedCard() {
        #expect(DeviceText.status(of: card.id, selected: card.id, phase: .noPicture).text == "No picture")
        #expect(DeviceText.status(of: card.id, selected: nil, phase: .noPicture).text == "Available")
    }

    @Test func summaryNamesFormatAudioAndMode() {
        var video = VideoSettings()
        video.format = mode(1920, 1080, 60)
        let text = DeviceText.summary(device: card, phase: .playing, video: video, audio: .pcm(channels: 2))
        #expect(text == "1080p60 MJPEG · PCM stereo · Lowest latency")
    }

    @Test func unsupportedAudioSaysWhatToDo() {
        let text = DeviceText.unsupportedExplanation(.unsupported("DTS"))
        #expect(text?.contains("PCM or Dolby Digital") == true)
        #expect(DeviceText.unsupportedExplanation(.pcm(channels: 2)) == nil)
    }

    @Test func judderWarningSuggestsACleanDisplay() {
        var video = VideoSettings()
        video.format = mode(1920, 1080, 60)
        let displays = [DisplayInfo(id: 1, name: "Wide", refreshRate: 75), DisplayInfo(id: 2, name: "Built-in", refreshRate: 120)]
        let text = DeviceText.judderWarning(video: video, current: displays[0], displays: displays)
        #expect(text?.contains("move to Built-in") == true)
    }
}

@Suite struct AudioLogicTests {
    @Test func volumeStaysInRangeAndUnmutes() {
        var audio = AudioSettings()
        audio.isMuted = true
        let louder = audio.adjustingVolume(by: AudioSettings.volumeStep)
        #expect(louder.volume == 1)
        #expect(!louder.isMuted)
        audio.volume = 0
        #expect(audio.adjustingVolume(by: -AudioSettings.volumeStep).volume == 0)
    }

    @Test func bufferChoicesRespectBothDevices() {
        let output = AudioDevice(uid: "o", name: "Out", inputChannels: 0, outputChannels: 2, sampleRate: 48_000, bufferFrameRange: 128...512)
        #expect(BufferSizes.choices(input: nil, output: output, current: 128) == [128, 256, 512])
        #expect(BufferSizes.choices(input: nil, output: output, current: 32) == [32, 128, 256, 512])
    }

    @Test func metersFollowTheFormat() {
        var status = AudioStatus()
        status.isRunning = true
        status.format = .dolbyDigital(channels: 6)
        #expect(Meter.activeChannels(status) == 6)
        status.format = .unsupported("DTS")
        #expect(Meter.activeChannels(status) == 0)
        #expect(Meter.level(0) == 0)
        #expect(Meter.level(1) == 1)
    }
}

@Suite struct ShortcutTests {
    private func resolve(_ characters: String?, keyCode: UInt16 = 0, modifiers: NSEvent.ModifierFlags = [],
                         context: ShortcutContext = ShortcutContext()) -> Shortcut? {
        ShortcutResolver.resolve(characters: characters, keyCode: keyCode, modifiers: modifiers, isRepeat: false, context: context)
    }

    @Test func lettersAreIgnoredWhileTyping() {
        let typing = ShortcutContext(isTextEditing: true)
        #expect(resolve("m", context: typing) == nil)
        #expect(resolve("m") == .toggleMute)
        #expect(resolve(",", modifiers: .command, context: typing) == .openInspector)
    }

    @Test func modifiedLettersPassThrough() {
        #expect(resolve("s", modifiers: .command) == nil)
    }

    @Test func fullScreenNeedsAPictureToEnterButNotToLeave() {
        #expect(resolve("f") == nil)
        #expect(resolve("f", context: ShortcutContext(canEnterFullScreen: true)) == .toggleFullScreen)
        #expect(resolve("f", context: ShortcutContext(isFullScreen: true)) == .toggleFullScreen)
    }

    @Test func arrowsStayWithFocusedControls() {
        #expect(resolve(nil, keyCode: KeyCode.upArrow) == .volumeUp)
        #expect(resolve(nil, keyCode: KeyCode.upArrow, context: ShortcutContext(arrowsBelongToControl: true)) == nil)
        // A list left focused behind fullscreen must not swallow the volume keys.
        let hidden = ShortcutContext(arrowsBelongToControl: true, isFullScreen: true)
        #expect(resolve(nil, keyCode: KeyCode.downArrow, context: hidden) == .volumeDown)
    }

    @Test func escapeOnlyWhenSomethingCanClose() {
        #expect(resolve(nil, keyCode: KeyCode.escape) == nil)
        #expect(resolve(nil, keyCode: KeyCode.escape, context: ShortcutContext(isInspectorShown: true)) == .escape)
    }
}

@Suite struct ChromeVisibilityTests {
    @Test func hidesAfterTheIdleDelay() {
        var chrome = ChromeVisibility()
        #expect(!chrome.isVisible(at: 0))
        chrome.activity(at: 10)
        #expect(chrome.isVisible(at: 11.9))
        #expect(!chrome.isVisible(at: 12))
    }

    @Test func staysWhilePinned() {
        var chrome = ChromeVisibility()
        chrome.activity(at: 0)
        chrome.isPopoverOpen = true
        #expect(chrome.isVisible(at: 100))
        #expect(chrome.timeUntilHidden(at: 100) == nil)
        chrome.isPopoverOpen = false
        chrome.hasKeyboardFocus = true
        #expect(chrome.isVisible(at: 100))
    }
}
