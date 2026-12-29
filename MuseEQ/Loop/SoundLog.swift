import AppKit
import CoreAudio
import os

/// A plain record of what the app plays, where it goes and what went wrong, so that silence can be explained later.
/// Lines also go to the Mac's own log, under this app's name.
final class SoundLog: Sendable {
    static let shared = SoundLog(file: .libraryDirectory.appending(path: "Logs/MuseEQ/Sound.log"))
    /// The file starts over beyond this size. One earlier file is kept.
    static let largest = 1_000_000

    private static let stamp = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits).\(secondFraction: .fractional(3))",
        timeZone: .current, calendar: .current)

    let file: URL
    private let system = Logger(subsystem: "com.legaultjm.MuseEQ", category: "sound")
    private let queue = DispatchQueue(label: "com.legaultjm.MuseEQ.soundlog", qos: .utility)

    init(file: URL) { self.file = file }

    func note(_ text: String) {
        system.notice("\(text, privacy: .public)")
        write(text)
    }

    func problem(_ text: String) {
        system.error("\(text, privacy: .public)")
        write("PROBLEM: \(text)")
    }

    private func write(_ text: String) {
        let now = Date.now
        queue.async { [file] in
            let line = Data("\(now.formatted(Self.stamp))  \(text)\n".utf8)
            let files = FileManager.default
            try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > Self.largest {
                let earlier = file.deletingPathExtension().appendingPathExtension("earlier.log")
                try? files.removeItem(at: earlier)
                try? files.moveItem(at: file, to: earlier)
            }
            guard let handle = try? FileHandle(forWritingTo: file) else {
                try? line.write(to: file)
                return
            }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }

    /// Waits until every line so far is in the file.
    func finish() { queue.sync {} }

    @MainActor func show() {
        note("Log opened. \(Self.output)")
        finish()
        NSWorkspace.shared.open(file)
    }

    static func decibels(_ peak: Float) -> String {
        peak > 0 ? "\(Int((20 * log10(peak)).rounded())) dB" : "silent"
    }

    /// Where the Mac is sending sound now.
    static var output: String {
        guard let device = try? AudioObjectID.system.read(
            kAudioHardwarePropertyDefaultOutputDevice, initial: AudioObjectID(kAudioObjectUnknown), action: "find the sound output"),
            device != kAudioObjectUnknown
        else { return "No sound output." }
        let name = (try? device.readString(kAudioObjectPropertyName, action: "read its name")) ?? "Unknown"
        let rate = (try? device.read(kAudioDevicePropertyNominalSampleRate, initial: 0.0, action: "read its rate")) ?? 0
        var words = "Output: \(name.trimmingCharacters(in: .whitespaces)), \(Int(rate)) Hz"
        if let volume: Float32 = setting(kAudioDevicePropertyVolumeScalar, of: device, initial: 0) { words += ", volume \(Int((volume * 100).rounded()))%" }
        if let muted: UInt32 = setting(kAudioDevicePropertyMute, of: device, initial: 0), muted != 0 { words += ", MUTED" }
        return words + "."
    }

    private static func setting<Value: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, of device: AudioObjectID, initial: Value) -> Value? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var value = initial, size = UInt32(MemoryLayout<Value>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}
