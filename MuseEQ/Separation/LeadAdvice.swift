import Accelerate

/// Why a lead stands out in a section, what covers it, and EQ changes that favor it.
/// Every statement comes from measuring the separated sound against the rest of the recording.
struct LeadAdvice: Equatable, Sendable {
    struct Move: Equatable, Identifiable, Sendable {
        let title: String
        let reason: String
        /// Usually one. Each gets its own slider once added.
        let bands: [EQBand]
        var id: UUID { bands[0].id }
    }

    var why: [String] = []
    var inTheWay = ""
    var moves: [Move] = []

    /// A sound to compare with the lead, named as it reads in a sentence.
    struct Other: Sendable {
        let name: String
        let channels: [[Float]]
        /// The song's most prominent sound is never lowered to help another.
        var isProtected = false
    }

    /// Decibels used to compare places for a change. Its real strength is set afterwards.
    static let step = 3.0
    /// The gentlest and strongest changes to suggest, in decibels.
    static let strengths = 3.0...9.0
    /// Boosts for sounds that play notes stay gentle, so that no note jumps out.
    static let gentlest = 3.0, gentleLimit = 6.0
    /// How much more a change must do for the lead than for everything else, in decibels.
    static let leastGain = 0.3

    init() {}

    init(_ lead: SongSounds.Sound, in sounds: SongSounds, of recording: URL, start: TimeInterval, length: TimeInterval) throws {
        func section(_ url: URL) throws -> LoopSource { try LoopSource(url: url, start: start, length: length) }
        let song = try section(recording)
        let own = try section(SongSounds.file(lead.id, for: recording)).channels
        let first = sounds.entries.first?.id
        self.init(
            name: lead.name.lowercased(),
            isDrum: lead.id == "drums" || SongSounds.drumParts.contains(lead.id), lead: own,
            recording: song.channels.count == own.count ? song.channels : own.map { _ in song.channels[0] },
            others: try sounds.others(than: lead.id).map {
                Other(
                    name: $0.name.lowercased(), channels: try section(SongSounds.file($0.id, for: recording)).channels,
                    isProtected: $0.id == first || $0.id == "vocal" || SongSounds.voiceParts.contains($0.id))
            },
            notes: SongSounds.isPitched(lead.id)
                ? PlayedNotes(own, of: lead, sampleRate: song.sampleRate) : nil,
            sampleRate: song.sampleRate, start: start)
    }

    /// `start` is where the section begins in the recording. All sounds cover the same section.
    init(
        name: String, isDrum: Bool = false, lead: [[Float]], recording: [[Float]], others: [Other],
        notes: PlayedNotes? = nil, sampleRate: Double, start: TimeInterval
    ) {
        let rest = zip(recording, lead).map { vDSP.subtract($0, $1) }
        guard let analyzer = BandAnalyzer(sampleRate: sampleRate) else { return }
        let frames = analyzer.frames(lead)
        let loudness = frames.map { $0.reduce(0, +) }
        guard let strongest = loudness.max(), strongest > 1e-9, !LoopAudio.isFaint(lead, in: recording) else {
            why = ["The \(name) cannot be heard in this section. Move the loop to another part of the song."]
            return
        }
        let sorted = loudness.sorted()
        let usual = sorted[Int(Double(sorted.count - 1) * 0.95)]
        let active = loudness.indices.filter { loudness[$0] > usual * 0.1 }

        // Compare only the moments when the lead is playing.
        let centers = analyzer.centers
        let own = Self.decibels(frames, at: active)
        let around = Self.decibels(analyzer.frames(rest), at: active)
        let covers = others.map { (name: $0.name, levels: Self.decibels(analyzer.frames($0.channels), at: active), isProtected: $0.isProtected) }
        let (its, has) = Self.isPlural(name) ? ("are", "have") : ("is", "has")
        let peak = own.max()!
        let margin = zip(own, around).map(-)

        // Why it stands out.
        let many = Self.isPlural(name)
        let (it, It, them) = many ? ("they", "They", "them") : ("it", "It", "it")
        let whilePlaying = many ? "they play" : "it plays"
        if let entrance = Self.entrance(loudness, usual: usual, seconds: analyzer.seconds) {
            why.append("\(It) \(many ? "come" : "comes") in at \(Self.time(start + entrance)). A new sound pulls your ear toward it.")
        }
        if let clear = Self.range(centers, where: { own[$0] > peak - 20 && margin[$0] > 3 }, value: { own[$0] }) {
            why.append("While \(whilePlaying), \(it) \(its) stronger than everything else together \(Self.words(clear)).")
        }
        let level = loudness.reduce(0, +) / Double(loudness.count)
        let hits = active.indices.filter { $0 == 0 || active[$0] > active[$0 - 1] + 1 }.count
        // Melodies have gaps too, so only drums are described this way.
        if isDrum, 10 * log10(usual / level) > 5, Double(hits) > Double(loudness.count) * analyzer.seconds / 2 {
            why.append("\(It) \(many ? "come" : "comes") in short hits with gaps between, so each hit is easy to notice.")
        }
        if !covers.isEmpty {
            let mine = Self.total(own)
            if covers.allSatisfy({ Self.total($0.levels) < mine }) {
                why.append("No other single sound here is as strong while \(whilePlaying).")
            }
        }
        if why.isEmpty { why = ["\(It) \(its) not clearly ahead of the other sounds in this section."] }

        // What gets in its way.
        func strongestCover(_ i: Int) -> (name: String, level: Double, isProtected: Bool)? {
            covers.map { ($0.name, $0.levels[i], $0.isProtected) }.max { $0.1 < $1.1 }
        }
        inTheWay = "Nothing covers \(them) much in the main range here."
        if let covered = Self.range(centers, where: { own[$0] > peak - 15 && margin[$0] < -3 }, value: { own[$0] - margin[$0] / 2 }) {
            let inside = centers.indices.filter { covered.contains(centers[$0]) }
            let cover = covers.max { a, b in Self.total(inside.map { a.levels[$0] }) < Self.total(inside.map { b.levels[$0] }) }
            if let cover {
                inTheWay = "The \(cover.name) \(Self.isPlural(cover.name) ? "cover" : "covers") \(them) \(Self.words(covered))."
            }
        }

        // Changes that favor the lead over the rest.
        func favor(_ band: EQBand) -> Double {
            let filter = Biquad(band, sampleRate: sampleRate)
            let gains = centers.map { filter.decibels(at: $0, sampleRate: sampleRate) }
            return Self.louder(own, by: gains) - Self.louder(around, by: gains)
        }
        func best(_ gain: Double, _ allowed: (Int) -> Bool) -> (band: EQBand, index: Int)? {
            var found: (band: EQBand, index: Int, value: Double)?
            for i in centers.indices where allowed(i) {
                for q in [0.8, 1.2, 1.8] {
                    let band = EQBand(frequency: Self.rounded(centers[i]), gain: gain, q: q)
                    let value = favor(band)
                    if value > max(0.05, found?.value ?? 0) { found = (band, i, value) }
                }
            }
            return found.map { ($0.band, $0.index) }
        }
        let lift = best(Self.step) { own[$0] > peak - 18 && margin[$0] > -3 }
        let second = lift.flatMap { first in
            best(Self.step) { own[$0] > peak - 24 && margin[$0] > 0 && abs(log2(centers[$0] / centers[first.index])) > 1.3 }
        }
        // Try each change on the real sound, and keep it only if it favors the lead.
        let (leadAlone, restAlone) = (lead.map { vDSP.floatToDouble($0) }, rest.map { vDSP.floatToDouble($0) })
        func change(_ channels: [[Double]], _ bands: [EQBand]) -> Double {
            let filters = bands.filters(sampleRate: sampleRate)
            let after = channels.map { FilterChain(filters)?.processLoop($0, sampleRate: sampleRate) ?? $0 }
            let before = Loudness.power(channels, sampleRate: sampleRate)
            guard before > 1e-12 else { return 0 }
            return 10 * log10(Loudness.power(after, sampleRate: sampleRate) / before)
        }
        let audibility = Audibility(recording, sampleRate: sampleRate)
        /// `extra` goes along at half the strength.
        func propose(_ title: String, _ reason: String, _ band: EQBand, extra: EQBand? = nil, isWanted: Bool = false) {
            // Matching loudness takes back much of a change, so make it strong enough to hear after that.
            var bands = [band] + (extra.map { [$0] } ?? [])
            func set(_ gain: Double) {
                bands[0].gain = gain
                if bands.count > 1 { bands[1].gain = gain / 2 }
            }
            let strongest = band.gain < 0 ? 6 : isDrum ? Self.strengths.upperBound : Self.gentleLimit
            let direction = band.gain < 0 ? -1.0 : 1
            set(direction * Self.strengths.lowerBound)
            while abs(bands[0].gain) < strongest, let audibility,
                audibility.difference(bands.filters(sampleRate: sampleRate)) < Audibility.clear
            { set(bands[0].gain + direction * 0.5) }
            let (mine, others) = (change(leadAlone, bands), change(restAlone, bands))
            guard isWanted || mine - others >= Self.leastGain else { return }
            if bands[0].title == nil { bands[0].title = title }
            moves.append(
                Move(title: title, reason: "\(reason) At \(Self.signed(bands[0].gain)): \(name) \(Self.signed(mine)), everything else \(Self.signed(others)).", bands: bands))
        }
        if !isDrum {
            // Sounds that play notes are shaped around the notes in this section, so a deep voice and a high one
            // get different places.
            let played = notes?.spread ?? centers.indices.first { own[$0] > peak - 20 }.map { (centers[$0], centers[$0], centers[$0]) }
            guard let (low, middle, high) = played else { return }
            let weights = centers.map { center in
                pow(10, Loudness.weighting(sampleRate: sampleRate).reduce(0) { $0 + $1.decibels(at: center, sampleRate: sampleRate) } / 10)
            }
            let moments = active.map { zip(frames[$0], weights).map(*) }
            /// How differently a change treats the notes: the gap between the most and least lifted moments.
            func unevenness(_ band: EQBand) -> Double {
                let filter = Biquad(band, sampleRate: sampleRate)
                let gains = centers.map { pow(10, filter.decibels(at: $0, sampleRate: sampleRate) / 10) }
                let lifts = moments.map { 10 * log10(vDSP.dot($0, gains) / max(vDSP.sum($0), 1e-20)) }.sorted()
                return lifts[Int(Double(lifts.count - 1) * 0.9)] - lifts[Int(Double(lifts.count - 1) * 0.1)]
            }
            /// The place in a range that favors the lead and treats its notes alike, near the middle if all else is equal.
            func gentle(_ range: ClosedRange<Double>, mustFavor: Bool) -> EQBand? {
                let middle = (range.lowerBound * range.upperBound).squareRoot()
                let steps = max(1, Int(log2(range.upperBound / range.lowerBound) * 6))
                var found: (band: EQBand, value: Double)?
                for step in 0...steps {
                    let frequency = range.lowerBound * pow(range.upperBound / range.lowerBound, Double(step) / Double(steps))
                    guard let near = centers.indices.min(by: { abs(log2(centers[$0] / frequency)) < abs(log2(centers[$1] / frequency)) }),
                        own[near] > peak - 30
                    else { continue }
                    // The narrowest is a last resort, where nothing wider would favor the lead.
                    for q in [0.4, 0.5, 0.6, 0.8] + (mustFavor ? [1.2] : []) {
                        let band = EQBand(frequency: Self.rounded(frequency), gain: 4.5, q: q)
                        let gain = favor(band)
                        if mustFavor, gain < Self.leastGain { continue }
                        let value = 0.5 * min(3, gain) - unevenness(band) - 2 * abs(log2(frequency / middle)) - (q > 1 ? 2 : 0)
                        if value > found?.value ?? -.infinity { found = (band, value) }
                    }
                }
                return found?.band
            }
            func company(_ frequency: Double) -> String {
                let i = centers.indices.min { abs(log2(centers[$0] / frequency)) < abs(log2(centers[$1] / frequency)) }!
                guard let cover = strongestCover(i) else { return "" }
                if cover.level > own[i] { return " The \(cover.name) \(Self.isPlural(cover.name) ? "are" : "is") stronger there and will rise with \(them)." }
                return cover.level > own[i] - 10 ? " The \(cover.name) will rise a little too." : ""
            }
            let isVoice = name.contains("vocal"), isSaxophone = name == "saxophone"
            let range = PlayedNotes.words(low, high)

            // A saxophone goes deeper from the lower half of its notes.
            if let band = gentle(low...max(low * 1.5, isSaxophone ? middle : high * 1.25), mustFavor: !isVoice && !isSaxophone) {
                let honk = isSaxophone
                    ? centers.indices.filter { (600...1200).contains(centers[$0]) }.max { own[$0] < own[$1] } : nil
                if let honk {
                    // A saxophone's depth is in its low notes, and its honk in a strong peak higher up.
                    var deep = band
                    deep.title = Self.lowNotes
                    var peak = EQBand(frequency: Self.rounded(centers[honk]), q: 1)
                    peak.title = "Honk"
                    propose(
                        "Make it deeper",
                        "This lifts the lower notes it plays here, around \(Self.hertz(deep.frequency)), and its honk, around \(Self.hertz(peak.frequency)), by half as much.",
                        deep, extra: peak, isWanted: true)
                } else {
                    propose(
                        "Make it fuller",
                        "This lifts the notes \(isVoice ? "sung" : "played") here, \(range).\(company(band.frequency))", band, isWanted: isVoice)
                }
            }
            // The upper overtones carry words and attack. They sit higher for a higher voice, but not in step with
            // the notes, because the shape of a mouth or an instrument matters as much.
            let bottom = 1_050 * (middle / 130).squareRoot()
            if let band = gentle(bottom...min(bottom * 3, 6_000), mustFavor: !isVoice) {
                propose(
                    "Make it clearer",
                    "This lifts the upper overtones of those notes, which carry the \(isVoice ? "words" : "attack and detail").\(company(band.frequency))",
                    band, isWanted: isVoice)
            }
        }
        for found in [lift, second].compactMap({ $0 }) where isDrum && !moves.contains(where: { $0.title == Self.liftTitle(found.band.frequency) }) {
            let i = found.index
            var reason = "This lifts \(Self.hertz(found.band.frequency)), where the \(name) "
            reason += margin[i] > 0
                ? "\(its) \(Self.amount(margin[i])) stronger than everything else together."
                : "\(Self.isPlural(name) ? "come" : "comes") closest to standing clear of everything else."
            if let cover = strongestCover(i), cover.level > own[i] - 10 { reason += " The \(cover.name) will rise a little too." }
            propose(Self.liftTitle(found.band.frequency), reason, found.band)
        }
        // Only where the two really overlap: lowering a range the lead is not in just thins the song.
        if let cut = best(-Self.step, { i in
            own[i] > peak - 20 && margin[i] < -6 && strongestCover(i)?.isProtected == false
        }), let cover = strongestCover(cut.index) {
            let i = cut.index
            var reason = "This lowers \(Self.hertz(cut.band.frequency)), where the \(name) \(has) some sound but "
            reason += "the \(cover.name) \(Self.isPlural(cover.name) ? "are" : "is") \(Self.amount(cover.level - own[i])) stronger."
            propose("Hold back the \(cover.name)", reason, cut.band)
        }
    }

    private static func isPlural(_ name: String) -> Bool { name.hasSuffix("s") && !name.hasSuffix("ss") }

    // MARK: Measuring

    private static func decibels(_ frames: [[Double]], at active: [Int]) -> [Double] {
        (0..<(frames.first?.count ?? 0)).map { band in
            10 * log10(active.reduce(1e-12) { $0 + frames[$1][band] } / Double(active.count))
        }
    }

    private static func total(_ levels: [Double]) -> Double {
        10 * log10(levels.reduce(1e-12) { $0 + pow(10, $1 / 10) })
    }

    /// Roughly how much louder a sound seems, in decibels, after a gain in each band.
    private static func louder(_ levels: [Double], by gains: [Double]) -> Double {
        func loudness(_ levels: [Double]) -> Double { levels.reduce(0) { $0 + pow(10, 0.03 * $1) } }
        return 10 * log2(loudness(zip(levels, gains).map(+)) / loudness(levels))
    }

    /// The frequencies around the best band that all pass the test, ignoring single gaps.
    static func range(
        _ centers: [Double], where passes: (Int) -> Bool, value: (Int) -> Double
    ) -> ClosedRange<Double>? {
        guard let best = centers.indices.filter(passes).max(by: { value($0) < value($1) }) else { return nil }
        var (low, high) = (best, best)
        while low > 0, passes(low - 1) || (low > 1 && passes(low - 2)) { low -= 1 }
        while high < centers.count - 1, passes(high + 1) || (high < centers.count - 2 && passes(high + 2)) { high += 1 }
        return centers[low]...centers[high]
    }

    /// When the sound starts, if the section begins without it.
    private static func entrance(_ loudness: [Double], usual: Double, seconds: Double) -> TimeInterval? {
        guard let first = loudness.firstIndex(where: { $0 > usual * 0.1 }) else { return nil }
        let time = Double(first) * seconds
        guard time > 1.5, loudness[..<first].allSatisfy({ $0 < usual * 0.01 || $0 == loudness[first - 1] }) else { return nil }
        return time
    }

    // MARK: Words

    static func rounded(_ frequency: Double) -> Double {
        let step = frequency < 100 ? 1.0 : frequency < 1000 ? 10 : 100
        return (frequency / step).rounded() * step
    }

    static func hertz(_ frequency: Double) -> String {
        let value = rounded(frequency)
        return value < 1000
            ? "\(Int(value)) Hz" : "\((value / 1000).formatted(.number.precision(.fractionLength(0...1)))) kHz"
    }

    private static func words(_ range: ClosedRange<Double>) -> String {
        if log2(range.upperBound / range.lowerBound) > 4 { return "across most of its range" }
        return log2(range.upperBound / range.lowerBound) < 0.5
            ? "around \(hertz((range.lowerBound * range.upperBound).squareRoot()))"
            : "from \(hertz(range.lowerBound)) to \(hertz(range.upperBound))"
    }

    private static func amount(_ decibels: Double) -> String { "\(Int(max(1, decibels.rounded()))) dB" }

    static func signed(_ decibels: Double) -> String {
        "\(decibels.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))) dB"
    }

    private static func time(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }

    static let lowNotes = "Low notes"

    private static func liftTitle(_ frequency: Double) -> String {
        switch frequency {
        case ..<70: "Make it deeper"
        case ..<120: "Give it more weight"
        case ..<350: "Make it fuller"
        case ..<800: "Give it more body"
        case ..<2000: "Make it clearer"
        case ..<6000: "Bring it forward"
        default: "Let it sparkle"
        }
    }
}

/// Estimates how much an EQ changes the character of a sound once loudness has been matched.
struct Audibility: Sendable {
    /// Average change, in decibels, that is easy to hear when switching back and forth.
    static let clear = 1.8
    /// Below this, a change is easily missed.
    static let faint = 1.2

    private let centers: [Double]
    private let sampleRate: Double
    /// Share of the measured loudness in each band.
    private let powers: [Double]
    /// How much each band matters to the ear.
    private let weights: [Double]

    init?(_ channels: [[Float]], sampleRate: Double) {
        guard let analyzer = BandAnalyzer(sampleRate: sampleRate) else { return nil }
        let frames = analyzer.frames(channels)
        guard !frames.isEmpty else { return nil }
        centers = analyzer.centers
        self.sampleRate = sampleRate
        let weighting = Loudness.weighting(sampleRate: sampleRate)
        let measured = centers.indices.map { band in
            let level = weighting.reduce(0) { $0 + $1.decibels(at: analyzer.centers[band], sampleRate: sampleRate) }
            return frames.reduce(0) { $0 + $1[band] } * pow(10, level / 10)
        }
        guard measured.reduce(0, +) > 1e-9 else { return nil }
        powers = measured
        weights = measured.map { pow($0, 0.3) }
    }

    func difference(_ filters: [Biquad]) -> Double {
        let gains = centers.map { center in
            filters.reduce(0) { $0 + $1.decibels(at: center, sampleRate: sampleRate) }
        }
        let after = zip(powers, gains).reduce(0) { $0 + $1.0 * pow(10, $1.1 / 10) }
        let matched = 10 * log10(after / powers.reduce(0, +))
        return zip(weights, gains).reduce(0) { $0 + $1.0 * abs($1.1 - matched) } / weights.reduce(0, +)
    }
}

/// Splits sound into frequency bands, by default a third of an octave wide, a few times a second.
struct BandAnalyzer {
    let centers: [Double]
    /// Time between frames.
    let seconds: Double
    let size: Int
    private let hop: Int
    private let fft: vDSP.FFT<DSPSplitComplex>
    private let window: [Float]
    private let bins: [Range<Int>]
    /// How much of each bin counts. Only for smooth bands.
    private let weights: [[Double]]?

    /// `resolution` is the finest detail in hertz, and `width` is in octaves. Smooth bands measure a tone the same
    /// wherever it falls between bins, which matters for low notes.
    init?(
        sampleRate: Double, resolution: Double = 5.5, from lowest: Double = 40, to highest: Double = 15_000,
        perOctave: Int = 6, width octaves: Double = 1.0 / 3, overlap: Int = 2, isSmooth: Bool = false
    ) {
        let log = Int(log2(sampleRate / resolution).rounded())
        size = 1 << log
        hop = size / overlap
        guard let fft = vDSP.FFT(log2n: vDSP_Length(log), radix: .radix2, ofType: DSPSplitComplex.self) else {
            return nil
        }
        self.fft = fft
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        seconds = Double(hop) / sampleRate
        let width = sampleRate / Double(size)
        centers = (0...Int(log2(highest / lowest) * Double(perOctave)))
            .map { lowest * pow(2, Double($0) / Double(perOctave)) }
            .filter { $0 < min(highest, sampleRate * 0.45) }
        if isSmooth {
            // A bell around each center, at least as wide as the window's own blur, scaled so a tone there reads in full.
            let limit = size / 2
            let shapes = centers.map { center -> (Range<Int>, [Double]) in
                let place = center / width
                let spread = max(place * octaves * 0.693 / 2, 1.2)
                let range = max(1, Int(place - 3 * spread))..<min(limit, Int(place + 3 * spread) + 2)
                let bell = range.map { exp(-0.5 * pow((Double($0) - place) / spread, 2)) }
                let tone = range.map { k -> Double in
                    let d = Double(k) - place
                    let sinc = abs(d) < 1e-6 ? 1 : sin(.pi * d) / (.pi * d)
                    return abs(1 - d * d) < 1e-6 ? 0.25 : pow(sinc / (1 - d * d), 2)
                }
                let read = zip(bell, tone).map(*).reduce(0, +) / tone.reduce(0, +)
                return (range, bell.map { $0 / read })
            }
            bins = shapes.map(\.0)
            weights = shapes.map(\.1)
            return
        }
        weights = nil
        bins = centers.map { center in
            let low = Int((center * pow(2, -octaves / 2) / width).rounded())
            return low..<max(low + 1, Int((center * pow(2, octaves / 2) / width).rounded()))
        }
    }

    /// Power in each band for each frame, both channels together.
    func frames(_ channels: [[Float]]) -> [[Double]] {
        guard let count = channels.first?.count, count >= size else { return [] }
        var real = [Float](repeating: 0, count: size / 2), imaginary = real
        return stride(from: 0, through: count - size, by: hop).map { at in
            var bands = [Double](repeating: 0, count: bins.count)
            for channel in channels {
                let frame = vDSP.multiply(channel[at..<(at + size)], window)
                real.withUnsafeMutableBufferPointer { r in
                    imaginary.withUnsafeMutableBufferPointer { i in
                        var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                        frame.withUnsafeBytes {
                            vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(size / 2))
                        }
                        fft.forward(input: split, output: &split)
                    }
                }
                for (b, range) in bins.enumerated() {
                    if let weights {
                        for (k, weight) in zip(range, weights[b]) {
                            bands[b] += weight * Double(real[k] * real[k] + imaginary[k] * imaginary[k])
                        }
                    } else {
                        for k in range { bands[b] += Double(real[k] * real[k] + imaginary[k] * imaginary[k]) }
                    }
                }
            }
            let scale = 1 / (Double(size) * Double(size))
            return bands.map { $0 * scale }
        }
    }
}
