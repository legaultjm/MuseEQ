import Foundation

/// A place where several changes in the same direction add up to too much.
struct PileUp: Equatable, Sendable {
    /// More than this in one place, in decibels, dulls or thins the rest of the song.
    static let limit = 10.0

    /// Where the total is strongest, and how strong it is there.
    let frequency: Double
    let total: Double
    /// The bands that add to it, strongest first.
    let bands: [EQBand]

    init?(_ bands: [EQBand], sampleRate: Double) {
        let filters = bands.filters(sampleRate: sampleRate)
        guard filters.count > 1 else { return nil }
        let worst = Self.frequencies.map { f in (f, filters.reduce(0) { $0 + $1.decibels(at: f, sampleRate: sampleRate) }) }
            .max { abs($0.1) < abs($1.1) }!
        guard abs(worst.1) > Self.limit else { return nil }
        let parts = bands.filter { $0.gain != 0 }
            .map { ($0, Biquad($0, sampleRate: sampleRate).decibels(at: worst.0, sampleRate: sampleRate)) }
            .filter { $0.1 * worst.1 > 0 && abs($0.1) >= 1 }
            .sorted { abs($0.1) > abs($1.1) }
        guard parts.count > 1 else { return nil }
        (frequency, total, self.bands) = (worst.0, worst.1, parts.map(\.0))
    }

    /// How much stronger or weaker the total is than the limit allows, in decibels.
    var excess: Double { abs(total) - Self.limit }

    /// Whether adding a change would push some place past the limit.
    static func wouldForm(adding new: [EQBand], to bands: [EQBand], sampleRate: Double) -> Bool {
        let before = bands.filters(sampleRate: sampleRate), added = new.filters(sampleRate: sampleRate)
        guard !before.isEmpty else { return false }
        return frequencies.contains { f in
            let old = before.reduce(0) { $0 + $1.decibels(at: f, sampleRate: sampleRate) }
            let change = added.reduce(0) { $0 + $1.decibels(at: f, sampleRate: sampleRate) }
            return abs(change) >= 1 && old * change > 0 && abs(old + change) > limit
        }
    }

    /// The same change, made only as strong as the limit leaves room for.
    static func fitted(_ new: [EQBand], to bands: [EQBand], sampleRate: Double) -> [EQBand] {
        for share in stride(from: 1.0, to: 0, by: -0.05) {
            let smaller = new.map { band in
                var band = band
                // In half decibels, rounded down, but never to nothing.
                if share < 1 { band.gain = (band.gain < 0 ? -1 : 1) * max(0.5, (abs(band.gain) * share * 2).rounded(.down) / 2) }
                return band
            }
            if !wouldForm(adding: smaller, to: bands, sampleRate: sampleRate) { return smaller }
        }
        return new
    }

    /// Twelve steps in each octave from 20 Hz to 20 kHz.
    private static let frequencies = (0..<120).map { 20 * pow(2, Double($0) / 12) }
}
