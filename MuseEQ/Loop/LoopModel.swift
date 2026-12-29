import Foundation
import Observation

/// What is saved beside each recording.
struct LoopSettings: Codable, Equatable, Sendable {
    var bands = EQBand.starting
    var start: TimeInterval = 0
    var length: TimeInterval = 15
    var matchesLoudness = false

    /// Matching used to be on unless it was turned off, so earlier files say "on" without anyone having chosen it.
    /// The choice has a new name since then, and theirs is ignored.
    private enum CodingKeys: String, CodingKey {
        case bands, start, length
        case matchesLoudness = "choseMatchedLoudness"
    }
}

extension LoopSettings {
    init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            bands: try saved.decode([EQBand].self, forKey: .bands), start: try saved.decode(TimeInterval.self, forKey: .start),
            length: try saved.decode(TimeInterval.self, forKey: .length),
            matchesLoudness: try saved.decodeIfPresent(Bool.self, forKey: .matchesLoudness) ?? false)
    }
}

/// One recording being looped and adjusted.
@MainActor
@Observable
final class LoopModel {
    static let maximumBands = 10
    /// A stem and its parts share this many points, so that the row of points stays readable.
    static let pointsPerStem = 3

    private(set) var recording: Recording?
    private(set) var waveform: Waveform?
    private(set) var isPlaying = false
    private(set) var render: LoopRender?
    private(set) var problem: String?
    /// The lead being worked on, or nil for none.
    private(set) var lead: SongSounds.Sound?
    /// The sound whose parts take the place of the song's stems.
    private(set) var openGroup: SongSounds.Sound.ID?
    /// Whether the lead is heard alone or with everything else. Choosing one always starts with it alone.
    var hearsAlone = false { didSet { if hearsAlone != oldValue, lead != nil { refresh() } } }
    private(set) var advice: LeadAdvice?
    /// What the graph shows of each sound measured in this section so far.
    private var pictures: [SongSounds.Sound.ID: StemPicture] = [:]
    /// The sounds measured in this section, including those that turned out to be silent.
    private var measured: Set<SongSounds.Sound.ID> = []
    /// Whether the pictures belong to an earlier position of the loop.
    private var isMeasuring = false
    /// The device whose EQ the curve has to fit, or nil for no limit. The points themselves stay as they are.
    var device: EQDevice? { didSet { if device != oldValue { refresh() } } }
    /// The headphone correction in use, or nil. It lies under every curve and is not part of the recording's own EQ.
    var headphone: HeadphoneCurve? { didSet { if headphone != oldValue { refresh() } } }
    /// The closest the device can come to the full curve, which is then what the full curve plays.
    private(set) var deviceFit: DeviceFit?
    var curve = Curve.full { didSet { playCurrentVersion() } }
    var settings = LoopSettings() {
        didSet {
            guard settings != oldValue, !isOpening else { return }
            needsSave = true
            history.note(oldValue.bands, settings.bands, for: self)
            refresh()
            if settings.start != oldValue.start || settings.length != oldValue.length { refreshAdvice() }
        }
    }

    @ObservationIgnored var willPlay: () -> Void = {}
    @ObservationIgnored private let player = LoopPlayer()
    @ObservationIgnored let history = EQHistory()
    /// What the log last said is playing.
    @ObservationIgnored private var logged = ""
    @ObservationIgnored private var isOpening = false
    @ObservationIgnored private var needsSave = false
    @ObservationIgnored private var source: LoopSource?
    @ObservationIgnored private var sourceRange: ClosedRange<TimeInterval>?
    @ObservationIgnored private var sourceURL: URL?
    private(set) var sounds: SongSounds?
    @ObservationIgnored private var adviceTask: Task<Void, Never>?
    /// What this recording is lowered by, in decibels, to leave room for boosts. Measured once.
    private(set) var level: Double?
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
    /// Time since the start of the loop.
    var loopPosition: TimeInterval? { player.position }

    init() {
        player.didFail = { [weak self] reason in
            self?.isPlaying = false
            self?.problem = "The sound stopped and could not be started again. Check the Mac's sound output, then press Play. \(reason)"
        }
    }

    func open(_ recording: Recording?) {
        guard recording != self.recording else { return }
        stop()
        save()
        history.forget(for: self)
        work?.cancel()
        work = nil
        needsRefresh = false
        waveformTask?.cancel()
        self.recording = recording
        waveform = nil
        render = nil
        deviceFit = nil
        level = nil
        source = nil
        sourceRange = nil
        sourceURL = nil
        problem = nil
        adviceTask?.cancel()
        advice = nil
        pictures = [:]
        measured = []
        lead = nil
        hearsAlone = false
        openGroup = nil
        sounds = recording.flatMap { SongSounds.load(for: $0.url) }
        if curve == .source { curve = .full }
        guard let recording else { return }

        isOpening = true
        settings = Self.load(for: recording) ?? LoopSettings()
        settings.bands = settings.bands.withShelves
        settings.length = settings.length.clamped(to: lengthRange)
        settings.start = settings.start.clamped(to: 0...latestStart)
        isOpening = false
        let url = recording.url
        waveformTask = Task {
            let waveform = await Task.detached { try? Waveform(url: url) }.value
            if !Task.isCancelled { self.waveform = waveform }
        }
        refresh()
        refreshAdvice()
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
        logged = ""
        player.stop()
    }

    // MARK: Leads

    /// What hearing everything is called, here and wherever it can be chosen.
    var everything: String { stemSounds.isEmpty ? "Whole song" : "All elements" }

    /// Works on a lead and plays it alone, or goes back to everything. Choosing a part, such as the kick, opens its group.
    func choose(_ lead: SongSounds.Sound?, in sounds: SongSounds? = nil) {
        let group = lead.flatMap { lead in
            (sounds ?? self.sounds)?.entries.first { $0.parts.contains { $0.id == lead.id } }?.id
                ?? (lead.id == openGroup ? openGroup : nil)
        }
        guard lead != self.lead || group != openGroup else {
            hearsAlone = lead != nil
            return
        }
        self.lead = lead
        hearsAlone = lead != nil
        openGroup = group
        self.sounds = sounds ?? self.sounds
        if lead == nil, curve == .source { curve = .full }
        refresh()
        refreshAdvice(keepsPictures: true)
    }

    /// Shows the chosen sound's parts in place of the song's stems, or goes back.
    func setOpen(_ opens: Bool) {
        guard let entry = chosenEntry, !entry.parts.isEmpty else { return }
        if opens { openGroup = entry.id } else { openGroup = nil }
        if lead != entry.sound {
            lead = entry.sound
            refresh()
        }
        refreshAdvice(keepsPictures: true)
    }

    /// Shows the song's sounds once they have been found.
    func use(_ sounds: SongSounds) {
        guard sounds != self.sounds else { return }
        self.sounds = sounds
        refreshAdvice()
    }

    /// The chosen sound, or the group that the chosen part belongs to.
    var chosenEntry: SongSounds.Entry? {
        sounds?.entries.first { entry in entry.id == lead?.id || entry.parts.contains { $0.id == lead?.id } }
    }

    /// The sound that stands out on the graph. None does while a group's parts are compared.
    var active: SongSounds.Sound? { lead?.id == openGroup ? nil : lead }

    /// What the graph and the brackets show: the song's leads and any other sound in use, or the opened group's parts.
    var stemSounds: [SongSounds.Sound] {
        guard let sounds else { return lead.map { [$0] } ?? [] }
        if let open = sounds.entries.first(where: { $0.id == openGroup }) { return open.parts }
        let leads = sounds.leads
        let used = sounds.others.filter { entry in
            entry.id == lead?.id || settings.bands.contains { band in band.lead == entry.id || entry.parts.contains { $0.id == band.lead } }
        }
        return (leads + used).map(\.sound)
    }

    /// The main sounds in this section, ready to draw together. Without separated sounds, this is the whole song.
    var stems: [ShownStem] {
        let sounds = stemSounds
        if sounds.isEmpty { return ShownStem.together(pictures[""].map { [("", "Whole song", $0)] } ?? [], chosen: "") }
        return ShownStem.together(
            sounds.compactMap { sound in pictures[sound.id].map { (sound.id, sound.name, $0) } }, chosen: active?.id)
    }

    /// Shown sounds that make no sound in this section.
    var silentStems: [SongSounds.Sound] {
        isMeasuring ? [] : stemSounds.filter { measured.contains($0.id) && pictures[$0.id] == nil }
    }

    /// Whether the chosen sound is heard alone where it hardly plays, so that nothing seems to come out.
    var isSilentAlone: Bool {
        guard let lead, hearsAlone, !isMeasuring else { return false }
        func isSilent(_ id: SongSounds.Sound.ID) -> Bool { measured.contains(id) && pictures[id] == nil }
        return isSilent(lead.id) || (lead.id == openGroup && !stemSounds.isEmpty && stemSounds.allSatisfy { isSilent($0.id) })
    }

    var colors: StemColors {
        StemColors(
            entries: sounds?.entries ?? [], leads: sounds?.leads.map(\.id) ?? [], bands: settings.bands, chosen: lead?.id, open: openGroup)
    }
    var look: StemLook { StemLook(chosen: active?.id, isOpen: openGroup != nil, isAlone: hearsAlone && lead != nil) }

    /// The notes the lead plays, if it is a sound that plays notes.
    var notes: PlayedNotes? { active.flatMap { pictures[$0.id]?.notes } }

    // MARK: Points

    /// The chosen sound and its parts. Their points are heard together as its curve.
    var ownSounds: Set<SongSounds.Sound.ID> { lead.map(members) ?? [] }

    private func members(_ sound: SongSounds.Sound) -> Set<SongSounds.Sound.ID> {
        Set([sound.id] + (sounds?.entries.first { $0.id == sound.id }?.parts.map(\.id) ?? []))
    }

    /// The bands made for the current lead.
    var leadBands: [EQBand] { settings.bands.filter { $0.lead.map(ownSounds.contains) == true } }

    /// The points to show, from low to high: all of them, or those of the chosen sound. For a part, that includes
    /// what its whole group already has. The shelves are kept apart.
    var shownPoints: [EQBand] {
        let points = settings.bands.filter { !settings.bands.isShelf($0.id) }
        guard lead != nil else { return points.sorted { $0.frequency < $1.frequency } }
        let group = Set((chosenEntry.map { [$0.sound] } ?? []).map(\.id)).union(ownSounds)
        return points.filter { $0.lead.map(group.contains) == true }.sorted { $0.frequency < $1.frequency }
    }

    /// How much one band changes each shown sound, in decibels. Changes too small to notice are left out.
    func reach(of band: EQBand) -> [SongSounds.Sound.ID: Double] {
        guard let recording, band.gain != 0, !stemSounds.isEmpty else { return [:] }
        return Dictionary(uniqueKeysWithValues: stemSounds.compactMap { sound in
            guard let change = pictures[sound.id]?.change(by: [band], sampleRate: recording.sampleRate), abs(change) >= 0.5 else { return nil }
            return (sound.id, change)
        })
    }

    /// Why no more points fit, or nil if there is room for this many.
    func refusal(adding count: Int) -> String? {
        if let entry = chosenEntry {
            let all = members(entry.sound)
            let have = settings.bands.filter { $0.lead.map(all.contains) == true }.count
            if have + count > Self.pointsPerStem {
                let points = "\(have) of \(Self.pointsPerStem) points"
                return "\(entry.name): \(points) used. Remove one to add this."
            }
        }
        let unused = settings.bands.filter { $0.gain == 0 && $0.lead == nil && !settings.bands.isShelf($0.id) }.count
        return settings.bands.count - unused + count > Self.maximumBands
            ? "All \(Self.maximumBands) EQ bands are used, counting the two shelves. Remove one to add this." : nil
    }

    /// Suggestions that have not been taken up yet.
    var openMoves: [LeadAdvice.Move] {
        (advice?.moves ?? []).filter { !Self.isTaken($0, in: leadBands) }
    }

    static func isTaken(_ move: LeadAdvice.Move, in bands: [EQBand]) -> Bool {
        bands.contains { band in
            move.bands.contains {
                (band.gain < 0) == ($0.gain < 0)
                    && (band.title == $0.title || abs(log2(band.frequency / $0.frequency)) < 0.25)
            }
        }
    }

    /// Where the changes add up to too much, if they do.
    var pileUp: PileUp? { recording.flatMap { PileUp(settings.bands, sampleRate: $0.sampleRate) } }

    /// The bands a suggestion would add now. They are weaker than suggested when other changes leave little room.
    func bands(for move: LeadAdvice.Move) -> [EQBand] {
        guard let recording else { return move.bands }
        return PileUp.fitted(move.bands, to: settings.bands, sampleRate: recording.sampleRate)
    }

    /// Returns the first band it added.
    @discardableResult func add(_ move: LeadAdvice.Move) -> EQBand.ID? {
        guard let lead else { return nil }
        if let refusal = refusal(adding: move.bands.count) {
            problem = refusal
            return nil
        }
        var added: EQBand.ID?
        var bands = settings.bands
        for var band in self.bands(for: move) {
            band.id = UUID()
            band.lead = lead.id
            band.leadName = lead.name
            added = added ?? band.id
            if bands.count < Self.maximumBands {
                bands.append(band)
            } else if let unused = bands.firstIndex(where: { $0.gain == 0 && $0.lead == nil && !bands.isShelf($0.id) }) {
                bands[unused] = band
            }
        }
        settings.bands = bands
        problem = nil
        if curve == .none { curve = .full }
        return added
    }

    func removeLeadBands() {
        let own = ownSounds
        settings.bands.removeAll { $0.lead.map(own.contains) == true }
    }

    /// Measures the sounds in the current section, and the lead against everything else, once the loop stops moving.
    private func refreshAdvice(keepsPictures: Bool = false) {
        adviceTask?.cancel()
        advice = nil
        // The old pictures stay up until the new ones are ready, so the screen does not jump.
        if !keepsPictures { isMeasuring = true }
        guard let recording else { return }
        let (lead, sounds, shown) = (lead, sounds, stemSounds)
        let (start, length, url) = (settings.start, settings.length, recording.url)
        adviceTask = Task {
            if !keepsPictures { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            let isStale = isMeasuring
            let missing = shown.filter { isStale || !measured.contains($0.id) }
            if !missing.isEmpty || (shown.isEmpty && (isStale || pictures[""] == nil)) {
                let found = await Task.detached(priority: .userInitiated) {
                    await StemPicture.measure(missing, of: url, start: start, length: length)
                }.value
                guard !Task.isCancelled else { return }
                if isStale { pictures = found } else { pictures.merge(found) { $1 } }
                measured = Set(missing.map(\.id)).union(isStale ? [] : measured)
                isMeasuring = false
            }
            guard let lead, let sounds else { return }
            let result = await Task.detached(priority: .userInitiated) {
                Result { try LeadAdvice(lead, in: sounds, of: url, start: start, length: length) }
            }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let advice): self.advice = advice
            case .failure(let error): problem = "Could not study this element. \(error.localizedDescription)"
            }
        }
    }

    /// Adds a flat point for the chosen sound where it is heard most, or for the whole song.
    @discardableResult func addBand() -> EQBand.ID? {
        if let refusal = refusal(adding: 1) {
            problem = refusal
            return nil
        }
        var band = EQBand()
        if let lead {
            band.lead = lead.id
            band.leadName = lead.name
            if let most = pictures[lead.id]?.heard?.points.max(by: { $0.height < $1.height }) {
                band.frequency = LeadAdvice.rounded(most.frequency).clamped(to: EQBand.frequencyRange)
            }
        }
        if settings.bands.count >= Self.maximumBands {
            settings.bands.removeAll { $0.gain == 0 && $0.lead == nil && !settings.bands.isShelf($0.id) }
        }
        settings.bands.append(band)
        problem = nil
        return band.id
    }

    func removeBand(_ id: EQBand.ID) {
        guard !settings.bands.isShelf(id) else { return }
        settings.bands.removeAll { $0.id == id }
        problem = nil
    }

    func resetBands() { settings.bands = EQBand.starting.map(\.copy) }

    private func playCurrentVersion() {
        guard isPlaying, let render, let source else { return }
        logWhatPlays(render[curve].audio)
        do {
            try player.play(
                render[curve].audio, section: section,
                sampleRate: source.sampleRate)
        } catch {
            isPlaying = false
            problem = "Could not play the loop. \(error.localizedDescription)"
        }
    }

    private func logWhatPlays(_ audio: LoopAudio) {
        guard let recording else { return }
        let what = lead.map { hearsAlone ? "\($0.name) alone" : "whole song, \($0.name) chosen" } ?? "whole song"
        let choice = switch curve { case .none: headphone == nil ? "no EQ" : "baseline"; case .source: "its EQ"; case .full: "full EQ" }
        var words = "\(recording.name), \(what), \(Int(settings.start)) s to \(Int(settings.start + settings.length)) s, \(choice)"
        if let headphone { words += ", headphones \(headphone.name)" }
        if let device = deviceFit?.device { words += ", fitted to \(device.name)" }
        guard words != logged else { return }
        logged = words
        SoundLog.shared.note("Loop: \(words). Loudest point \(SoundLog.decibels(audio.peak)).")
    }

    /// Prepares every version in the background. Changes made meanwhile are picked up afterwards,
    /// so dragging a control keeps updating the sound without a queue building up.
    private func refresh() {
        needsRefresh = true
        guard work == nil, let recording else { return }
        work = Task {
            while needsRefresh, !Task.isCancelled {
                needsRefresh = false
                let settings = settings
                let range = settings.start...(settings.start + settings.length)
                let (lead, own, device, headphone) = (lead, ownSounds, device, headphone)
                let url =
                    hearsAlone
                    ? lead.map { SongSounds.file($0.id, for: recording.url) } ?? recording.url : recording.url
                let known = level
                let ready = range == sourceRange && url == sourceURL ? source : nil
                let result = await Task.detached { () -> Result<(LoopSource, LoopRender, DeviceFit?, Double), any Error> in
                    Result {
                        let source =
                            try ready
                            ?? LoopSource(
                                url: url, start: settings.start, length: settings.length)
                        let level = try known ?? LoopRender.level(for: recording.url)
                        let fit = device.map { DeviceFit(settings.bands + (headphone?.bands ?? []), on: $0, sampleRate: source.sampleRate) }
                        return (
                            source,
                            LoopRender(
                                source, bands: settings.bands, leads: own, device: fit?.bands, deviceShift: fit?.shift ?? 0, headphone: headphone,
                                level: level, matchesLoudness: settings.matchesLoudness), fit, level
                        )
                    }
                }.value
                guard !Task.isCancelled else { return }
                switch result {
                case .success((let source, let render, let fit, let level)):
                    self.level = level
                    // A sound lines up with its recording, so only a new range starts over.
                    if range != sourceRange { section += 1 }
                    self.source = source
                    self.render = render
                    deviceFit = fit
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

    /// Whether there is anything to export.
    var canExport: Bool { recording != nil && (headphone != nil || settings.bands.contains { $0.gain != 0 }) }

    /// The full EQ for a device, or for an app without limits. What is being played makes no difference.
    func export(as title: String, for device: EQDevice?) async -> EQExport? {
        guard let recording else { return nil }
        let context = EQExport.Context(
            title: title, start: settings.start, length: settings.length, sampleRate: recording.sampleRate, bands: settings.bands, headphone: headphone)
        return await Task.detached(priority: .userInitiated) { EQExport(context, on: device) }.value
    }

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
