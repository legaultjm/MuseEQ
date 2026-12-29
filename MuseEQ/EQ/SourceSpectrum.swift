import Foundation

/// How strong each frequency of a sound is while it plays, compared with the song around it.
struct SourceSpectrum: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        let frequency: Double
        /// Decibels below the strongest part of the song.
        let level: Double
    }

    /// The quietest level worth drawing.
    static let floor = -60.0

    /// How tall to draw a level, from 0 to 1. Ten decibels less seems about half as loud, so it is half as tall.
    static func height(_ level: Double) -> Double {
        let least = pow(2, floor / 10)
        return max(0, (pow(2, level / 10) - least) / (1 - least))
    }

    let points: [Point]
    /// Power of the strongest part of the song while the sound plays, which the levels are measured from.
    let top: Double

    /// Both cover the same section. Returns nil if the sound is silent there.
    init?(_ sound: [[Float]], in song: [[Float]], sampleRate: Double) {
        guard
            let analyzer = BandAnalyzer(
                sampleRate: sampleRate, resolution: 1.4, from: 20, to: 20_000, perOctave: 12, width: 1.0 / 6)
        else { return nil }
        let own = analyzer.frames(sound)
        let powers = own.map { $0.reduce(0, +) }
        guard let strongest = powers.max(), strongest > 1e-9 else { return nil }
        // Leave out the pauses, so a sound that plays rarely still shows its true level.
        let playing = powers.indices.filter { powers[$0] > strongest * 0.05 }
        func average(_ frames: [[Double]]) -> [Double] {
            analyzer.centers.indices.map { band in
                playing.reduce(0) { $0 + frames[$1][band] } / Double(playing.count)
            }
        }
        let around = analyzer.frames(song)
        guard around.count == own.count, let top = average(around).max(), top > 0 else { return nil }
        self.top = top
        points = zip(analyzer.centers, average(own)).map {
            Point(frequency: $0, level: max(Self.floor, 10 * log10(max($1, 1e-20) / top)))
        }
    }
}

/// The same picture moment by moment, ready to follow the loop as it plays.
struct LiveSpectrum: Equatable, Sendable {
    private let frequencies: [Double]
    private let seconds: Double
    /// Decibels below the strongest moment of the song, for each moment and frequency.
    private let moments: [[Float]]

    init?(_ sound: [[Float]], in song: [[Float]], sampleRate: Double) {
        guard
            let analyzer = BandAnalyzer(
                sampleRate: sampleRate, from: 20, to: 20_000, perOctave: 12, width: 1.0 / 6, overlap: 4)
        else { return nil }
        // Wrap the ends around, because the loop does.
        func frames(_ channels: [[Float]]) -> [[Double]] {
            analyzer.frames(channels.map { $0.suffix(analyzer.size / 2) + $0 + $0.prefix(analyzer.size / 2) })
        }
        let own = frames(sound)
        guard let top = frames(song).lazy.compactMap({ $0.max() }).max(), top > 1e-12, !own.isEmpty else { return nil }
        frequencies = analyzer.centers
        seconds = analyzer.seconds
        moments = own.map { $0.map { Float(max(SourceSpectrum.floor, 10 * log10(max($0, 1e-20) / top))) } }
    }

    /// The picture at a time in the loop.
    func points(at time: TimeInterval) -> [SourceSpectrum.Point] {
        let place = max(0, time / seconds)
        let first = Int(place) % moments.count, next = (first + 1) % moments.count
        let blend = place - place.rounded(.down)
        return frequencies.indices.map { i in
            SourceSpectrum.Point(
                frequency: frequencies[i],
                level: Double(moments[first][i]) * (1 - blend) + Double(moments[next][i]) * blend)
        }
    }
}

/// How a sound seems to the ear over time, rather than how much power it has.
///
/// Follows loudness models in outline: ten decibels less seems half as loud, other sounds can cover part of
/// it, and loudness takes about a tenth of a second to build up. Counting a note only while it sounds, so that
/// gaps add nothing, is a choice made here to bring out held notes.
///
/// The ear joins a note's overtones into one sound at the note's own pitch, even when the overtones are the
/// loudest part. So each known note also carries the loudness of its whole stack at its own frequency.
///
/// Drums are heard as hits, not notes. Counting time would favor ringing cymbals over a kick that is silent
/// between its hits, so drums count by how loud they are at their strongest moments.
struct HeardSpectrum: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        let frequency: Double
        /// From 0 to 1.
        let height: Double
    }

    /// Seconds for loudness to build up as a note is held, and to fade after it.
    private static let held = (rise: 0.1, fall: 0.05)
    /// Power that can no longer be heard, compared with the strongest moment.
    private static let quiet = 1e-5
    /// The share of the section that counts as a drum's strongest moments.
    private static let hits = 0.1
    /// Other sounds start to cover this one when they are about five decibels stronger.
    private static let cover = 0.3

    /// What stays with you from the whole section, heard within the song.
    let points: [Point]

    init?(_ sound: [[Float]], in song: [[Float]], sampleRate: Double, notes: PlayedNotes? = nil, isDrum: Bool = false) {
        guard sound.count == song.count, let ear = EarAnalyzer(sampleRate: sampleRate) else { return nil }
        let own = ear.frames(sound, width: 1.0 / 6, isLoud: isDrum)
        // Sounds cover each other within about a third of an octave, and low ones reach upward.
        let rest = ear.frames(zip(song, sound).map { zip($0, $1).map(-) }, width: 1.0 / 3, spreads: true, isLoud: isDrum)
        guard let top = own.lazy.compactMap({ $0.max() }).max(), top > 1e-12, rest.count == own.count else { return nil }

        func loudness(_ power: Double, under other: Double) -> Double {
            let hidden = other * Self.cover / top + Self.quiet
            return pow(power / top + hidden, 0.3) - pow(hidden, 0.3)
        }
        let instant = zip(own, rest).map { zip($0, $1).map { loudness($0, under: $1) } }
        let within = zip(instant, Self.settled(instant, Self.held, step: ear.seconds)).map { zip($0, $1).map(min) }

        if isDrum {
            let count = max(1, Int(Double(within.count) * Self.hits))
            let strongest = ear.centers.indices.map { band in
                within.map { $0[band] }.sorted(by: >).prefix(count).reduce(0, +) / Double(count)
            }
            let most = max(strongest.max() ?? 0, .leastNormalMagnitude)
            points = zip(ear.centers, strongest).map { Point(frequency: $0, height: $1 / most) }
            return
        }

        // At each moment the ear follows the strongest parts, so they count for more than the rest.
        var sums = [Double](repeating: 0, count: ear.centers.count)
        let stacks = (notes?.notes ?? []).map { (note: $0, bands: ear.overtones(of: $0.frequency)) }
        for (i, moment) in within.enumerated() {
            guard let strongest = moment.max(), strongest > 0 else { continue }
            var heard = moment.map { $0 * $0 / strongest }
            let time = Double(i) * ear.seconds
            let sounding = stacks.filter { $0.note.presence(at: time) == 1 }
            // Notes that share an overtone share its loudness.
            var claims = [Int: Double]()
            for stack in sounding { for part in stack.bands { claims[part.band, default: 0] += 1 } }
            for stack in sounding {
                let whole = stack.bands.reduce(0) { $0 + moment[$1.band] * $1.weight / claims[$1.band]! }
                heard[stack.bands[0].band] = max(heard[stack.bands[0].band], whole)
            }
            for band in sums.indices { sums[band] += heard[band] }
        }
        let most = max(sums.max() ?? 0, .leastNormalMagnitude)
        points = zip(ear.centers, sums).map { Point(frequency: $0, height: $1 / most) }
    }

    /// Lets loudness build up and fade. Goes around twice, because the loop repeats.
    private static func settled(
        _ moments: [[Double]], _ time: (rise: Double, fall: Double), step: Double
    ) -> [[Double]] {
        let (rise, fall) = (1 - exp(-step / time.rise), 1 - exp(-step / time.fall))
        var now = [Double](repeating: 0, count: moments.first?.count ?? 0), result = moments
        for _ in 0..<2 {
            for (i, moment) in moments.enumerated() {
                for band in now.indices {
                    now[band] += (moment[band] - now[band]) * (moment[band] > now[band] ? rise : fall)
                }
                result[i] = now
            }
        }
        return result
    }
}

/// Splits a loop into frequency bands the way the ear does: sharp in time for high notes, sharp in pitch for low ones.
private struct EarAnalyzer {
    /// E0, so that the bands fall exactly on notes.
    private static let lowest = 440 * pow(2, -53.0 / 12)
    /// Finest detail in hertz, and the semitones above the lowest band that it is used for.
    private static let parts: [(resolution: Double, steps: Range<Double>, overlap: Int)] = [
        (5.5, 0..<32, 16), (11, 32..<50, 8), (22, 50..<74, 4), (44, 74..<120, 2),
    ]

    let centers: [Double]
    let seconds: Double
    private let sampleRate: Double

    init?(sampleRate: Double) {
        let analyzers = Self.analyzers(sampleRate: sampleRate, width: 1)
        guard analyzers.count == Self.parts.count else { return nil }
        self.sampleRate = sampleRate
        centers = analyzers.flatMap(\.centers)
        seconds = analyzers[0].seconds
    }

    private static func analyzers(sampleRate: Double, width: Double) -> [BandAnalyzer] {
        parts.compactMap { part in
            BandAnalyzer(
                sampleRate: sampleRate, resolution: part.resolution,
                from: lowest * pow(2, part.steps.lowerBound / 12), to: lowest * pow(2, (part.steps.upperBound - 0.5) / 12),
                perOctave: 12, width: width, overlap: part.overlap, isSmooth: true)
        }
    }

    /// The bands of a note and its overtones. Overtones closer together than a critical band count as one.
    func overtones(of frequency: Double) -> [(band: Int, weight: Double)] {
        var last = -1.0
        return (1...16).compactMap { n in
            let place = frequency * Double(n)
            let band = Int((12 * log2(place / centers[0])).rounded())
            guard centers.indices.contains(band), place < 6_000 || n == 1 else { return nil }
            let bark = Self.bark(place)
            defer { last = bark }
            return (band, n == 1 ? 1 : min(1, bark - last))
        }
    }

    /// Power in each band as the ear weighs it. `spreads` adds how far each sound covers its neighbors, and `isLoud`
    /// weighs for music at a normal listening level, where the ear hears low sounds better than in quiet ones.
    func frames(_ channels: [[Float]], width: Double, spreads: Bool = false, isLoud: Bool = false) -> [[Double]] {
        let parts = Self.analyzers(sampleRate: sampleRate, width: width).map { analyzer in
            // Wrap the ends around, because the loop does.
            analyzer.frames(channels.map { $0.suffix(analyzer.size / 2) + $0 + $0.prefix(analyzer.size / 2) })
        }
        let weights = centers.map(isLoud ? Self.loudSensitivity : Self.sensitivity)
        // Covering falls by about 10 dB for each critical band upward, and 27 dB downward.
        let steps = zip(centers, centers.dropFirst()).map { Self.bark($1) - Self.bark($0) }
        let (up, down) = (steps.map { pow(10, -$0) }, steps.map { pow(10, -2.7 * $0) })
        let count = parts.map(\.count).min() ?? 0
        return (0..<count).map { i in
            var bands = parts.flatMap { $0[i] }
            if spreads {
                for b in steps.indices { bands[b + 1] = max(bands[b + 1], bands[b] * up[b]) }
                for b in steps.indices.reversed() { bands[b] = max(bands[b], bands[b + 1] * down[b]) }
            }
            return zip(bands, weights).map(*)
        }
    }

    /// The standard A-weighting, as power: how well the ear hears each frequency at a moderate volume.
    private static func sensitivity(_ frequency: Double) -> Double {
        let f = frequency * frequency
        let a = 12_194.0 * 12_194 * f * f
            / ((f + 20.6 * 20.6) * ((f + 107.7 * 107.7) * (f + 737.9 * 737.9)).squareRoot() * (f + 12_194 * 12_194))
        return a * a * 1.585
    }

    /// Sensitivity as power at 80 phons, from the equal-loudness contours of ISO 226. They end near 10 kHz, so above
    /// that it falls like the A-weighting.
    private static func loudSensitivity(_ frequency: Double) -> Double {
        guard frequency <= 10_000 else { return loudSensitivity(10_000) * sensitivity(frequency) / sensitivity(10_000) }
        let place = max(frequency, contour[0].frequency)
        let next = max(1, contour.firstIndex { $0.frequency >= place } ?? contour.count - 1)
        let (low, high) = (contour[next - 1], contour[next])
        let share = log(place / low.frequency) / log(high.frequency / low.frequency)
        return pow(10, (80 - level(low) * (1 - share) - level(high) * share) / 10)
    }

    private typealias Contour = (frequency: Double, exponent: Double, transfer: Double, threshold: Double)

    /// The sound level that seems as loud as 80 decibels at 1 kHz.
    private static func level(_ point: Contour) -> Double {
        let sum = 0.00447 * (pow(10, 0.025 * 80) - 1.15)
            + pow(0.4 * pow(10, (point.threshold + point.transfer) / 10 - 9), point.exponent)
        return 10 / point.exponent * log10(sum) - point.transfer + 94
    }

    private static let contour: [Contour] = [
        (20, 0.532, -31.6, 78.5), (25, 0.506, -27.2, 68.7), (31.5, 0.480, -23.0, 59.5), (40, 0.455, -19.1, 51.1),
        (50, 0.432, -15.9, 44.0), (63, 0.409, -13.0, 37.5), (80, 0.387, -10.3, 31.5), (100, 0.367, -8.1, 26.5),
        (125, 0.349, -6.2, 22.1), (160, 0.330, -4.5, 17.9), (200, 0.315, -3.1, 14.4), (250, 0.301, -2.0, 11.4),
        (315, 0.288, -1.1, 8.6), (400, 0.276, -0.4, 6.2), (500, 0.267, 0, 4.4), (630, 0.259, 0.3, 3.0),
        (800, 0.253, 0.5, 2.2), (1_000, 0.250, 0, 2.4), (1_250, 0.246, -2.7, 3.5), (1_600, 0.244, -4.1, 1.7),
        (2_000, 0.243, -1.0, -1.3), (2_500, 0.243, 1.7, -4.2), (3_150, 0.243, 2.5, -6.0), (4_000, 0.242, 1.2, -5.4),
        (5_000, 0.242, -2.1, -1.5), (6_300, 0.245, -7.1, 6.0), (8_000, 0.254, -11.2, 12.6), (10_000, 0.271, -10.7, 13.9),
    ]

    /// Position on the ear's own scale of critical bands.
    private static func bark(_ frequency: Double) -> Double {
        13 * atan(0.00076 * frequency) + 3.5 * atan(pow(frequency / 7_500, 2))
    }
}

/// What the fill behind the curves shows.
enum FrequencyView: String, CaseIterable {
    case section, heard, live
}
