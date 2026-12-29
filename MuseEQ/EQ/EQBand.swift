import Foundation

struct EQBand: Identifiable, Codable, Equatable, Sendable {
    enum Shape: String, Codable, CaseIterable, Sendable {
        case lowShelf, peak, highShelf
    }

    static let frequencyRange = 20.0...20_000
    static let gainRange = -12.0...12
    static let qRange = 0.3...10

    var id = UUID()
    var shape = Shape.peak
    var frequency = 1000.0
    /// Decibels.
    var gain = 0.0
    var q = 1.0
    /// The lead this band was made for, and how it reads in a list.
    var lead: SongSounds.Sound.ID?
    var leadName: String?
    /// What the band does, in plain words.
    var title: String?

    /// The same band under a new identity.
    var copy: EQBand {
        var band = self
        band.id = UUID()
        return band
    }

    /// Whether it is meant to lower the sound, even when it is set to zero.
    var lowers: Bool { gain < 0 || (gain == 0 && title?.hasPrefix("Hold back") == true) }

    /// What it can be set to. A suggestion keeps its direction. Your own points and the shelves go both ways.
    var gains: ClosedRange<Double> {
        title == nil ? Self.gainRange : lowers ? Self.gainRange.lowerBound...0 : 0...Self.gainRange.upperBound
    }

    /// What the change does in a word or two, for a small label.
    var shortTitle: String {
        guard let title else {
            return switch shape {
            case .lowShelf: "Bass shelf"
            case .highShelf: "Treble shelf"
            case .peak: "Point"
            }
        }
        if title.hasPrefix("Hold back") { return "Hold back" }
        let word = ["Make it ", "Give it more ", "Let it ", "Bring it "].first { title.hasPrefix($0) }.map { String(title.dropFirst($0.count)) } ?? title
        return word.prefix(1).uppercased() + word.dropFirst()
    }

    /// The whole song's flat bass and treble shelves. A shelf has half its effect at its frequency, so a treble shelf at
    /// 10 kHz does little that can be heard. At 6.5 kHz it reaches cymbals and the sharp edges of voices.
    static let starting = [
        EQBand(shape: .lowShelf, frequency: 100, q: 0.7),
        EQBand(shape: .highShelf, frequency: 6_500, q: 0.7),
    ]
}

/// A second-order filter using the RBJ Audio EQ Cookbook formulas, normalized so a0 is 1.
struct Biquad: Equatable, Sendable {
    var b0, b1, b2, a1, a2: Double

    init(b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double) {
        self.b0 = b0 / a0
        self.b1 = b1 / a0
        self.b2 = b2 / a0
        self.a1 = a1 / a0
        self.a2 = a2 / a0
    }

    init(_ band: EQBand, sampleRate: Double) {
        let a = pow(10, band.gain / 40)
        let w = 2 * .pi * min(band.frequency, sampleRate * 0.49) / sampleRate
        let c = cos(w)
        let alpha = sin(w) / (2 * band.q)
        let s = 2 * a.squareRoot() * alpha
        switch band.shape {
        case .peak:
            self.init(
                b0: 1 + alpha * a, b1: -2 * c, b2: 1 - alpha * a,
                a0: 1 + alpha / a, a1: -2 * c, a2: 1 - alpha / a)
        case .lowShelf:
            self.init(
                b0: a * ((a + 1) - (a - 1) * c + s),
                b1: 2 * a * ((a - 1) - (a + 1) * c),
                b2: a * ((a + 1) - (a - 1) * c - s),
                a0: (a + 1) + (a - 1) * c + s,
                a1: -2 * ((a - 1) + (a + 1) * c),
                a2: (a + 1) + (a - 1) * c - s)
        case .highShelf:
            self.init(
                b0: a * ((a + 1) + (a - 1) * c + s),
                b1: -2 * a * ((a - 1) + (a + 1) * c),
                b2: a * ((a + 1) + (a - 1) * c - s),
                a0: (a + 1) - (a - 1) * c + s,
                a1: 2 * ((a - 1) - (a + 1) * c),
                a2: (a + 1) - (a - 1) * c - s)
        }
    }

    /// Gain in decibels at a frequency.
    func decibels(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * .pi * frequency / sampleRate
        func power(_ x0: Double, _ x1: Double, _ x2: Double) -> Double {
            let real = x0 + x1 * cos(w) + x2 * cos(2 * w)
            let imaginary = x1 * sin(w) + x2 * sin(2 * w)
            return real * real + imaginary * imaginary
        }
        return 10 * log10(power(b0, b1, b2) / power(1, a1, a2))
    }
}

extension [EQBand] {
    /// The whole song's bass and treble shelves. They are always there.
    var bassShelf: EQBand? { first { $0.shape == .lowShelf && $0.lead == nil } }
    var trebleShelf: EQBand? { first { $0.shape == .highShelf && $0.lead == nil } }
    func isShelf(_ id: EQBand.ID) -> Bool { id == bassShelf?.id || id == trebleShelf?.id }

    /// Whether nothing has been changed yet.
    var isStarting: Bool {
        count == EQBand.starting.count
            && zip(self, EQBand.starting).allSatisfy { $0.shape == $1.shape && $0.frequency == $1.frequency && $0.gain == $1.gain && $0.q == $1.q }
    }

    /// Brings bands saved by earlier versions up to date: the flat middle bands they started with go, and
    /// anything that was changed stays. A treble shelf that was never used moves to where it now starts.
    var withShelves: [EQBand] {
        var bands = filter { band in
            !(band.shape == .peak && band.lead == nil && band.gain == 0 && band.q == 1 && [250, 1000, 3500].contains(band.frequency))
        }
        if let i = bands.firstIndex(where: { $0.shape == .highShelf && $0.lead == nil }),
            bands[i].gain == 0, bands[i].frequency == 10_000, bands[i].q == 0.7
        { bands[i].frequency = EQBand.starting[1].frequency }
        if bands.bassShelf == nil { bands.insert(EQBand.starting[0].copy, at: 0) }
        if bands.trebleShelf == nil { bands.append(EQBand.starting[1].copy) }
        return bands
    }

    /// Filters for the bands that change anything. Empty means the sound passes through untouched.
    func filters(sampleRate: Double) -> [Biquad] {
        filter { $0.gain != 0 }.map { Biquad($0, sampleRate: sampleRate) }
    }
}
