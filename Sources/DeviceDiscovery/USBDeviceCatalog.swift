import AVFoundation
import CaptureContracts
import CoreAudio
import os

/// External video capture devices, joined with their USB descriptors and HDMI audio input.
public final class USBDeviceCatalog: DeviceCatalog, @unchecked Sendable {
    private let queue = DispatchQueue(label: "DeviceDiscovery.usb", qos: .userInitiated)
    // Everything below is confined to `queue`.
    private var subscribers: [UUID: AsyncStream<[DeviceDescriptor]>.Continuation] = [:]
    private var current: [DeviceDescriptor]?
    private var pending: DispatchWorkItem?

    private let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified)
    private var observers: [NSObjectProtocol] = []
    private var audioListener: AudioObjectPropertyListenerBlock?

    public init() {
        observers = [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.scheduleScan()
            }
        }
        // The card's audio device can appear after its video device.
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleScan() }
        var devices = CoreAudioInputs.address(kAudioHardwarePropertyDevices)
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devices, queue, listener) == noErr {
            audioListener = listener
        } else {
            Logger(subsystem: "DeviceDiscovery", category: "audio").error("Audio hot-plug listener failed")
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        if let audioListener {
            var devices = CoreAudioInputs.address(kAudioHardwarePropertyDevices)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devices, queue, audioListener)
        }
        subscribers.values.forEach { $0.finish() }
    }

    public func devices() -> AsyncStream<[DeviceDescriptor]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let key = UUID()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                queue.async { self.subscribers[key] = nil }
            }
            queue.async {
                self.subscribers[key] = continuation
                if let current = self.current { continuation.yield(current) } else { self.scan() }
            }
        }
    }

    public func rescan() async {
        await withCheckedContinuation { done in
            queue.async {
                self.scan()
                done.resume()
            }
        }
    }

    private func scheduleScan() {
        queue.async { [weak self] in
            guard let self else { return }
            self.pending?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.scan() }
            self.pending = work
            self.queue.asyncAfter(deadline: .now() + .milliseconds(300), execute: work)
        }
    }

    private func scan() {
        let list = read()
        guard list != current else { return }
        current = list
        subscribers.values.forEach { $0.yield(list) }
    }

    private func read() -> [DeviceDescriptor] {
        let video = discovery.devices.filter { device in
            let transport = UInt32(bitPattern: device.transportType)
            return !device.isContinuityCamera && device.deviceType == .external
                && transport != kAudioDeviceTransportTypeVirtual && transport != kAudioDeviceTransportTypeBuiltIn
        }
        guard !video.isEmpty else { return [] }
        let usbDevices = USBRegistry.devices()
        let inputs = CoreAudioInputs.list()

        return video.map { device in
            let identity = Matching.usbIdentity(fromUniqueID: device.uniqueID)
            let match = usbDevices.first { $0.info.usb == identity }
            let info = match?.info
            let frames = match?.service.configurationDescriptor().map(UVCDescriptors.frames(inConfiguration:)) ?? []
            let wire = UVCDescriptors.wireFormats(from: frames)
            let audio = info.flatMap { info in
                Matching.audioInput(for: info.usb, serial: info.serial,
                                    others: usbDevices.filter { $0.info.usb != info.usb }.map { ($0.info.usb, $0.info.serial) },
                                    inputs: inputs)
            }
            let edid = Matching.edidSupport(for: info?.usb)
            return DeviceDescriptor(
                id: DeviceID(rawValue: device.uniqueID), kind: .usb, name: device.localizedName,
                usb: info?.usb, linkSpeed: info?.linkSpeed, wireFormats: wire,
                formats: Matching.formats(from: device.formats.map(Self.mode), frames: frames),
                audioDeviceUID: audio?.uid, audioInputChannels: audio?.channels ?? 0, edidSupport: edid,
                warnings: Matching.warnings(wireFormats: wire, linkSpeed: info?.linkSpeed, bcdUSB: info?.bcdUSB,
                                            edidSupport: edid, audioDeviceUID: audio?.uid))
        }
        // Discovery order is not guaranteed.
        .sorted { ($0.name, $0.id.rawValue) < ($1.name, $1.id.rawValue) }
    }

    private static func mode(_ format: AVCaptureDevice.Format) -> Matching.Mode {
        let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        return Matching.Mode(width: Int(size.width), height: Int(size.height),
                             pixelFormat: CMFormatDescriptionGetMediaSubType(format.formatDescription),
                             frameRates: format.videoSupportedFrameRateRanges.map(\.maxFrameRate))
    }
}
