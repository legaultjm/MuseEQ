import Foundation
import Observation

/// What is saved beside each recording.
struct LoopSettings: Codable, Equatable, Sendable {
    var bands = EQBand.starting
    var start: TimeInterval = 0
    var length: TimeInterval = 15
    var matchesLoudness = true
}

/// One recording being looped and adjusted.
@MainActor
@Observable
final class LoopModel {
    static let maximumBands = 10

    private(set) var recording: Recording?
    private(set) var waveform: Waveform?
    private(set) var isPlaying = false
    private(set) var render: LoopRender?
    private(set) var problem: String?
    /// The separated sound being heard alone, or nil for the whole recording.
    var heard: SongSounds.Sound? {
        didSet { if heard != oldValue, !isOpening { refresh() } }
    }
    var usesCurve = true { didSet { playCurrentVersion() } }
    var settings = LoopSettings() {
        didSet {
            guard settings != oldValue, !isOpening else { return }
            needsSave = true
            refresh()
        }
    }

    @ObservationIgnored var willPlay: () -> Void = {}
    @ObservationIgnored private let player = LoopPlayer()
    @ObservationIgnored private var isOpening = false
    @ObservationIgnored private var needsSave = false
    @ObservationIgnored private var source: LoopSource?
    @ObservationIgnored private var sourceRange: ClosedRange<TimeInterval>?
    @ObservationIgnored private var sourceURL: URL?
    /// Changes whenever different audio is looped, so playback knows to start from the beginning.
    @ObservationIgnored private var section = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var needsRefresh = false
    @ObservationIgnored private var waveformTask: Task<Void, Never>?

    var lengthRange: ClosedRange<TimeInterval> {
        let duration = recording?.duration ?? 30
        return min(10, duration)...min(30, duration)
    }
    var latestStart: TimeInterval { max(0, (recording?.duration ?? 0) - settings.length) }
    var position: TimeInterval? { player.position.map { $0 + settings.start } }

    func open(_ recording: Recording?) {
        guard recording != self.recording else { return }
        stop()
        save()
        work?.cancel()
        work = nil
        needsRefresh = false
        waveformTask?.cancel()
        self.recording = recording
        waveform = nil
        render = nil
        source = nil
        sourceRange = nil
        sourceURL = nil
        problem = nil
        isOpening = true
        heard = nil
        isOpening = false
        guard let recording else { return }

        isOpening = true
        settings = Self.load(for: recording) ?? LoopSettings()
        settings.length = settings.length.clamped(to: lengthRange)
        settings.start = settings.start.clamped(to: 0...latestStart)
        isOpening = false
        let url = recording.url
        waveformTask = Task {
            let waveform = await Task.detached { try? Waveform(url: url) }.value
            if !Task.isCancelled { self.waveform = waveform }
        }
        refresh()
    }

    func moveLoop(to start: TimeInterval) {
        settings.start = start.clamped(to: 0...latestStart)
    }

    func setLength(_ length: TimeInterval) {
        var changed = settings
        changed.length = length.clamped(to: lengthRange)
        changed.start = changed.start.clamped(
            to: 0...max(0, (recording?.duration ?? 0) - changed.length))
        settings = changed
    }

    func togglePlayback() { isPlaying ? stop() : play() }

    func play() {
        guard recording != nil else { return }
        willPlay()
        isPlaying = true
        section += 1
        playCurrentVersion()
    }

    func stop() {
        isPlaying = false
        player.stop()
    }

    func addBand() {
        guard settings.bands.count < Self.maximumBands else { return }
        settings.bands.append(EQBand())
    }

    func removeBand(_ id: EQBand.ID) { settings.bands.removeAll { $0.id == id } }

    private func playCurrentVersion() {
        guard isPlaying, let render, let source else { return }
        do {
            try player.play(
                usesCurve ? render.fullCurve : render.noCurve, section: section,
                sampleRate: source.sampleRate)
        } catch {
            isPlaying = false
            problem = "Could not play the loop. \(error.localizedDescription)"
        }
    }

    /// Prepares both versions in the background. Changes made meanwhile are picked up afterwards,
    /// so dragging a control keeps updating the sound without a queue building up.
    private func refresh() {
        needsRefresh = true
        guard work == nil, let recording else { return }
        work = Task {
            while needsRefresh, !Task.isCancelled {
                needsRefresh = false
                let settings = settings
                let range = settings.start...(settings.start + settings.length)
                let url = heard.map { SongSounds.file($0.id, for: recording.url) } ?? recording.url
                let ready = range == sourceRange && url == sourceURL ? source : nil
                let result = await Task.detached { () -> Result<(LoopSource, LoopRender), any Error> in
                    Result {
                        let source =
                            try ready
                            ?? LoopSource(
                                url: url, start: settings.start, length: settings.length)
                        return (
                            source,
                            LoopRender(
                                source, bands: settings.bands,
                                matchesLoudness: settings.matchesLoudness)
                        )
                    }
                }.value
                guard !Task.isCancelled else { return }
                switch result {
                case .success((let source, let render)):
                    // A sound lines up with its recording, so only a new range starts over.
                    if range != sourceRange { section += 1 }
                    self.source = source
                    self.render = render
                    sourceRange = range
                    sourceURL = url
                    problem = nil
                    playCurrentVersion()
                case .failure(let error):
                    stop()
                    problem = "Could not read this recording. \(error.localizedDescription)"
                }
            }
            save()
            work = nil
        }
    }

    // MARK: Saving

    private static func settingsURL(for recording: Recording) -> URL {
        recording.url.deletingPathExtension().appendingPathExtension("museeq.json")
    }

    private static func load(for recording: Recording) -> LoopSettings? {
        guard let data = try? Data(contentsOf: settingsURL(for: recording)) else { return nil }
        return try? JSONDecoder().decode(LoopSettings.self, from: data)
    }

    func save() {
        guard needsSave, let recording else { return }
        do {
            try JSONEncoder().encode(settings)
                .write(to: Self.settingsURL(for: recording), options: .atomic)
            needsSave = false
        } catch {
            problem = "Could not save your EQ. \(error.localizedDescription)"
        }
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
