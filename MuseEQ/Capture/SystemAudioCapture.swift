import AudioToolbox
import CoreAudio
import Foundation

/// Records everything playing through the default output device, except MuseEQ itself.
///
/// The tap is tied to the device's own stream. A global stereo mixdown tap looks equivalent, but
/// macOS resamples it even when every rate matches, so its samples differ from what was played.
@MainActor
final class SystemAudioCapture {
    private(set) var writer: CaptureWriter?
    /// Called when the output device or its format changes, which ends the recording.
    var onOutputChanged: (() -> Void)?

    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var listeners: [(AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyListenerBlock)] = []

    func start(writingTo url: URL) throws {
        precondition(writer == nil, "Capture is already running")
        do {
            try startTap(writingTo: url)
        } catch {
            stop()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private func startTap(writingTo url: URL) throws {
        let ownProcess = AudioObjectID.process(pid: getpid()).map { [$0] } ?? []
        let output = try AudioObjectID.system.read(
            kAudioHardwarePropertyDefaultOutputDevice,
            initial: AudioObjectID(kAudioObjectUnknown), action: "find the sound output")
        let description = CATapDescription(
            __excludingProcesses: ownProcess.map { NSNumber(value: $0) },
            andDeviceUID: try output.readString(
                kAudioDevicePropertyDeviceUID, action: "identify the sound output"),
            withStream: 0)
        description.name = "MuseEQ capture"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try CoreAudioError.check(
            AudioHardwareCreateProcessTap(description, &tap), "capture system audio")

        let format = try tap.read(
            kAudioTapPropertyFormat, initial: AudioStreamBasicDescription(),
            action: "read the audio format")

        // The tap is the only input, with drift compensation off, so nothing is resampled.
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MuseEQ capture",
            kAudioAggregateDeviceUIDKey: "com.legaultjm.MuseEQ.capture.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: false,
                ]
            ],
        ]
        try CoreAudioError.check(
            AudioHardwareCreateAggregateDevice(composition as CFDictionary, &device),
            "create the capture device")

        let writer = try CaptureWriter(url: url, format: format)
        self.writer = writer
        try CoreAudioError.check(
            AudioDeviceCreateIOProcIDWithBlock(&ioProc, device, nil, Self.ioBlock(for: writer)),
            "connect to the capture device")
        try CoreAudioError.check(AudioDeviceStart(device, ioProc), "start recording")

        listen(to: kAudioHardwarePropertyDefaultOutputDevice, on: .system)
        listen(to: kAudioTapPropertyFormat, on: tap)
    }

    @discardableResult
    func stop() -> CaptureStats? {
        for (object, selector, block) in listeners {
            var address = AudioObjectPropertyAddress(selector)
            AudioObjectRemovePropertyListenerBlock(object, &address, .main, block)
        }
        listeners = []
        if let ioProc {
            AudioDeviceStop(device, ioProc)
            AudioDeviceDestroyIOProcID(device, ioProc)
        }
        ioProc = nil
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        device = AudioObjectID(kAudioObjectUnknown)
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        tap = AudioObjectID(kAudioObjectUnknown)
        defer { writer = nil }
        return writer?.finish()
    }

    /// Built outside the main actor because Core Audio calls it on its own real-time thread.
    private nonisolated static func ioBlock(for writer: CaptureWriter) -> AudioDeviceIOBlock {
        { _, input, inputTime, _, _ in
            let time = inputTime.pointee
            writer.append(
                input, sampleTime: time.mFlags.contains(.sampleTimeValid) ? time.mSampleTime : nil)
        }
    }

    private func listen(to selector: AudioObjectPropertySelector, on object: AudioObjectID) {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.onOutputChanged?() }
        }
        var address = AudioObjectPropertyAddress(selector)
        if AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr {
            listeners.append((object, selector, block))
        }
    }
}
