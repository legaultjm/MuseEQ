import SwiftUI

/// What the graph shows of one sound in the looped section. It does not depend on which sound is chosen.
struct StemPicture: Sendable {
    let section: SourceSpectrum
    let live: LiveSpectrum?
    let heard: HeardSpectrum?
    /// The notes it plays, if it is a sound that plays notes.
    let notes: PlayedNotes?

    /// Returns nil if the sound is silent here, or as good as silent. `sound` is nil for the whole song.
    init?(_ channels: [[Float]], of sound: SongSounds.Sound?, in song: LoopSource) {
        guard !LoopAudio.isFaint(channels, in: song.channels), let section = SourceSpectrum(channels, in: song.channels, sampleRate: song.sampleRate) else { return nil }
        self.section = section
        live = LiveSpectrum(channels, in: song.channels, sampleRate: song.sampleRate)
        notes = sound.flatMap {
            SongSounds.isPitched($0.id)
                ? PlayedNotes(channels, of: $0, sampleRate: song.sampleRate) : nil
        }
        heard = HeardSpectrum(channels, in: song.channels, sampleRate: song.sampleRate, notes: notes,
            isDrum: sound.map { !SongSounds.isPitched($0.id) } ?? false)
    }

    /// The ranges that hold nearly all of a picture, split where two octaves or more are almost empty. A drum kit can
    /// have two, the kick's and the cymbals'.
    static func mainRanges(_ picture: [(frequency: Double, height: Double)]) -> [ClosedRange<Double>] {
        // How loud the sound is next to the others makes no difference to where it is.
        let most = picture.map(\.height).max() ?? 0
        guard most > 0 else { return [] }
        let points = picture.map { (frequency: $0.frequency, height: $0.height / most) }
        let all = points.reduce(0) { $0 + $1.height }
        guard all > 0 else { return [] }
        var pieces: [[(frequency: Double, height: Double)]] = [[]], quiet: [(frequency: Double, height: Double)] = []
        for point in points {
            if point.height <= 0.11 { quiet.append(point); continue }
            if let first = quiet.first, let last = quiet.last, last.frequency >= first.frequency * 4 {
                pieces.append([])
            } else {
                pieces[pieces.count - 1] += quiet
            }
            quiet = []
            pieces[pieces.count - 1].append(point)
        }
        return pieces.compactMap { piece in
            let total = piece.reduce(0) { $0 + $1.height }
            guard total > all * 0.1 else { return nil }
            func reached(_ part: Double) -> Double {
                var sum = 0.0
                return piece.first { sum += $0.height; return sum >= total * part }?.frequency ?? piece.last!.frequency
            }
            // Room for a sound that is a single tone.
            let (low, high) = (reached(0.07), reached(0.93))
            return high > low * 1.2 ? low...high : low / 1.1...high * 1.1
        }
    }

    /// How much a change lifts or lowers this sound here, in decibels as the ear weighs it.
    func change(by bands: [EQBand], sampleRate: Double) -> Double {
        let filters = bands.filters(sampleRate: sampleRate), ear = Loudness.weighting(sampleRate: sampleRate)
        var before = 0.0, after = 0.0
        for point in section.points where point.frequency < sampleRate / 2 {
            func total(_ filters: [Biquad]) -> Double { filters.reduce(0) { $0 + $1.decibels(at: point.frequency, sampleRate: sampleRate) } }
            let power = pow(10, (point.level + total(ear)) / 10)
            before += power
            after += power * pow(10, total(filters) / 10)
        }
        return before > 0 ? 10 * log10(after / before) : 0
    }

    /// Measures several sounds side by side. No sounds means the whole song, under an empty name.
    static func measure(
        _ sounds: [SongSounds.Sound], of recording: URL, start: TimeInterval, length: TimeInterval
    ) async -> [SongSounds.Sound.ID: StemPicture] {
        guard let song = try? LoopSource(url: recording, start: start, length: length) else { return [:] }
        guard !sounds.isEmpty else { return StemPicture(song.channels, of: nil, in: song).map { ["": $0] } ?? [:] }
        return await withTaskGroup(of: (SongSounds.Sound.ID, StemPicture?).self) { group in
            for sound in sounds {
                group.addTask {
                    let own = try? LoopSource(url: SongSounds.file(sound.id, for: recording), start: start, length: length)
                    return (sound.id, own.flatMap { StemPicture($0.channels, of: sound, in: song) })
                }
            }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
    }
}

/// A sound as drawn on the graph. Levels share one scale with the other sounds, so that heights can be compared.
/// What is most heard keeps a scale of its own, because one held melody would press all the others flat.
struct ShownStem: Identifiable, Sendable {
    let id: SongSounds.Sound.ID
    let name: String
    let picture: StemPicture
    let isChosen: Bool
    /// Added to its section levels, in decibels.
    var shift = 0.0

    /// Puts the levels on one scale.
    static func together(
        _ stems: [(id: SongSounds.Sound.ID, name: String, picture: StemPicture)], chosen: SongSounds.Sound.ID?
    ) -> [ShownStem] {
        let top = stems.map(\.picture.section.top).max() ?? 1
        return stems.map {
            ShownStem(
                id: $0.id, name: $0.name, picture: $0.picture, isChosen: $0.id == chosen,
                shift: 10 * log10($0.picture.section.top / top))
        }
    }

    /// Heights from 0 to 1.
    var sectionHeights: [(frequency: Double, height: Double)] {
        picture.section.points.map { ($0.frequency, SourceSpectrum.height($0.level + shift)) }
    }
    var heardHeights: [(frequency: Double, height: Double)] {
        (picture.heard?.points ?? []).map { ($0.frequency, $0.height) }
    }
    func liveHeights(at time: TimeInterval) -> [(frequency: Double, height: Double)] {
        (picture.live?.points(at: time) ?? []).map { ($0.frequency, SourceSpectrum.height($0.level)) }
    }

    /// Where the sound is in what the graph shows, so that its bracket always fits the shape above it. While the graph
    /// moves with the music, `time` is the place in the loop. Empty if the sound is silent there.
    func ranges(in view: FrequencyView, at time: TimeInterval? = nil) -> [ClosedRange<Double>] {
        switch view {
        case .section: return StemPicture.mainRanges(sectionHeights)
        case .heard: return StemPicture.mainRanges(heardHeights)
        case .live:
            guard let time else { return StemPicture.mainRanges(sectionHeights) }
            // The moments just around now, so that a bracket moves with the music without flickering.
            let moments = stride(from: -0.4, through: 0.4, by: 0.1).map { liveHeights(at: max(0, time + $0)) }
            guard let first = moments.first else { return [] }
            let blend = first.indices.map { i in
                (frequency: first[i].frequency, height: moments.reduce(0) { $0 + $1[i].height } / Double(moments.count))
            }
            return blend.contains { $0.height > 0.03 } ? StemPicture.mainRanges(blend) : []
        }
    }
}

/// How a sound is drawn. Its color says which sound it is, for its frequencies and its EQ alike. Being chosen shows
/// in two ways: full color instead of pale, and a solid EQ curve instead of a dashed one.
struct StemLook {
    static let dash: [CGFloat] = [6, 4]
    static let totalWidth = 5.0
    /// The total when something else is heard.
    static let device = StrokeStyle(lineWidth: 1.5, dash: [2, 3])
    static let unheardTotal = StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.5, 5])
    let chosen: SongSounds.Sound.ID?
    /// Whether one sound's parts are shown, so everything else is background.
    var isOpen = false
    /// Whether only the chosen sound is heard, so the others leave just a trace.
    var isAlone = false

    /// With nothing chosen, every sound counts as active.
    func isActive(_ sound: SongSounds.Sound.ID?) -> Bool { chosen == nil ? !(isOpen && sound == nil) : sound == chosen }

    private func tone(_ sound: SongSounds.Sound.ID?, _ colors: StemColors) -> Color {
        isActive(sound) ? colors[sound] : colors[sound].mix(with: .gray, by: 0.3)
    }

    func fill(_ sound: SongSounds.Sound.ID, _ colors: StemColors) -> (fill: Color, edge: Color) {
        let color = tone(sound, colors)
        if chosen == nil { return (color.opacity(0.2), color.opacity(0.7)) }
        if isAlone, !isActive(sound) { return (color.opacity(0.03), color.opacity(0.12)) }
        return isActive(sound) ? (color.opacity(0.32), color.opacity(0.8)) : (color.opacity(0.14), color.opacity(0.45))
    }

    func line(_ sound: SongSounds.Sound.ID?, _ colors: StemColors) -> (color: Color, style: StrokeStyle) {
        isActive(sound)
            ? (tone(sound, colors), StrokeStyle(lineWidth: 2.5))
            : (tone(sound, colors).opacity(0.9), StrokeStyle(lineWidth: 1.75, dash: Self.dash))
    }
}

/// Gives every sound its own color, the same on the graph, its bracket and its points.
///
/// A part, such as the kick, wears its group's color until the group is opened. Then each part gets its own color,
/// and sounds outside the group turn gray.
struct StemColors: Equatable {
    static let palette: [Color] = [.orange, .green, .purple, .yellow, .teal, .brown, .mint, .indigo]
    /// The song's leads come first, so their colors never depend on what is chosen or changed.
    let order: [SongSounds.Sound.ID]
    /// The group each part belongs to.
    let groups: [SongSounds.Sound.ID: SongSounds.Sound.ID]
    /// The opened group's parts, in order.
    let parts: [SongSounds.Sound.ID]
    let open: SongSounds.Sound.ID?

    init(entries: [SongSounds.Entry] = [], leads: [SongSounds.Sound.ID], bands: [EQBand], chosen: SongSounds.Sound.ID?, open: SongSounds.Sound.ID? = nil) {
        let groups = Dictionary(entries.flatMap { entry in entry.parts.map { ($0.id, entry.id) } }) { first, _ in first }
        order = (leads + bands.leads.map(\.id) + [chosen].compactMap { $0 }).map { groups[$0] ?? $0 }.reduce(into: []) {
            if !$0.contains($1) { $0.append($1) }
        }
        self.groups = groups
        self.open = open
        parts = entries.first { $0.id == open }?.parts.map(\.id) ?? []
    }

    /// The sound whose color this one wears, or nil for the whole song and sounds outside the opened group.
    func owner(_ sound: SongSounds.Sound.ID?) -> SongSounds.Sound.ID? {
        guard let sound else { return nil }
        guard let open else { return groups[sound] ?? sound }
        return sound == open || parts.contains(sound) ? sound : nil
    }

    subscript(_ sound: SongSounds.Sound.ID?) -> Color {
        if sound == HeadphoneCurve.owner { return .pink }
        guard let owner = owner(sound) else { return .gray }
        func color(_ group: SongSounds.Sound.ID) -> Color? { order.firstIndex(of: group).map { Self.palette[$0 % Self.palette.count] } }
        guard let open, let part = parts.firstIndex(of: owner) else { return color(owner) ?? .gray }
        let free = Self.palette.filter { $0 != color(open) }
        return free[part % free.count]
    }
}
