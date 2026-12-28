import AVFoundation
import AppKit
import Observation

struct Recording: Identifiable, Equatable {
    let url: URL
    let duration: TimeInterval
    let sampleRate: Double
    let channels: Int

    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }

    init?(url: URL) {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        self.url = url
        sampleRate = file.fileFormat.sampleRate
        channels = Int(file.fileFormat.channelCount)
        duration = Double(file.length) / sampleRate
    }
}

@MainActor
@Observable
final class RecorderModel {
    struct Notice: Equatable {
        var text: String
        var offersPrivacySettings = false
    }

    private(set) var isRecording = false
    private(set) var elapsed: TimeInterval = 0
    private(set) var level: Float = 0
    private(set) var hasHeardSound = false
    private(set) var recordings: [Recording] = []
    private(set) var playing: Recording?
    private(set) var exclusiveApps: [String] = []
    var notice: Notice?
    @ObservationIgnored var willUseSound: () -> Void = {}
    @ObservationIgnored var didRecord: (Recording) -> Void = { _ in }

    @ObservationIgnored private let capture = SystemAudioCapture()
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var currentURL: URL?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Task<Void, Never>?

    init(folder: URL = .applicationSupportDirectory.appending(path: "MuseEQ/Recordings")) {
        self.folder = folder
        capture.onOutputChanged = { [weak self] in
            self?.stopRecording(
                because: "Recording stopped because the sound output changed. Everything up to that point was saved.")
        }
        reload()
        ticker = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                self?.refresh(checkingExclusiveMode: tick % 20 == 0)
                tick += 1
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    func toggleRecording() {
        isRecording ? stopRecording() : startRecording()
    }

    func startRecording() {
        guard !isRecording else { return }
        stopPlayback()
        willUseSound()
        notice = nil
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let stamp = Date.now.formatted(
                .verbatim(
                    "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
                    timeZone: .current, calendar: .current))
            let url = folder.appending(path: "\(stamp).caf")
            try capture.start(writingTo: url)
            currentURL = url
            elapsed = 0
            hasHeardSound = false
            isRecording = true
        } catch {
            notice = Notice(text: error.localizedDescription, offersPrivacySettings: true)
        }
    }

    func stopRecording(because reason: String? = nil) {
        guard isRecording, let url = currentURL else { return }
        let stats = capture.stop() ?? CaptureStats()
        isRecording = false
        currentURL = nil
        level = 0
        reload()
        notice = Self.notice(for: stats, reason: reason)
        if stats.frames == 0 { try? FileManager.default.removeItem(at: url) }
        if !stats.isSilent, let recording = recordings.first(where: { $0.url.lastPathComponent == url.lastPathComponent }) {
            didRecord(recording)
        }
    }

    static func notice(for stats: CaptureStats, reason: String?) -> Notice? {
        if stats.writeError != noErr {
            return Notice(
                text: "Some audio could not be saved (error \(stats.writeError)). Do not rely on this recording.")
        }
        if stats.isSilent {
            return Notice(
                text: "Only silence was recorded. Check that music was playing, and that MuseEQ is allowed to record system audio.",
                offersPrivacySettings: true)
        }
        if stats.missingFrames > 0 {
            return Notice(
                text: "Some sound was skipped while recording, so this recording has a gap. Record it again if you want a perfect copy.")
        }
        return reason.map { Notice(text: $0) }
    }

    func togglePlayback(_ recording: Recording) {
        if playing == recording { return stopPlayback() }
        guard !isRecording else { return }
        willUseSound()
        do {
            let player = try AVAudioPlayer(contentsOf: recording.url)
            guard player.play() else { throw CocoaError(.fileReadUnknown) }
            self.player = player
            playing = recording
        } catch {
            notice = Notice(text: "Could not play \(recording.name).")
        }
    }

    func stopPlayback() {
        player?.stop()
        player = nil
        playing = nil
    }

    func reveal(_ recording: Recording) {
        NSWorkspace.shared.activateFileViewerSelecting([recording.url])
    }

    func reload() {
        let files =
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        recordings =
            files.filter { $0.pathExtension == "caf" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .compactMap(Recording.init)
    }

    private func refresh(checkingExclusiveMode: Bool) {
        if isRecording, let writer = capture.writer {
            let stats = writer.stats
            elapsed = Double(stats.frames) / writer.format.mSampleRate
            level = stats.level
            hasHeardSound = !stats.isSilent
        }
        if let player, !player.isPlaying { stopPlayback() }
        if checkingExclusiveMode {
            let apps = ExclusiveMode.owners()
                .map { NSRunningApplication(processIdentifier: $0)?.localizedName ?? "Another app" }
                .sorted()
            if apps != exclusiveApps { exclusiveApps = apps }
        }
    }
}
