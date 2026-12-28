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

    /// A level set of bands to start from.
    static let starting = [
        EQBand(shape: .lowShelf, frequency: 100, q: 0.7),
        EQBand(frequency: 250),
        EQBand(frequency: 1000),
        EQBand(frequency: 3500),
        EQBand(shape: .highShelf, frequency: 10_000, q: 0.7),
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
    /// Filters for the bands that change anything. Empty means the sound passes through untouched.
    func filters(sampleRate: Double) -> [Biquad] {
        filter { $0.gain != 0 }.map { Biquad($0, sampleRate: sampleRate) }
    }
}
