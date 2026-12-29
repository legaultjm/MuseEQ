import Accelerate
import Foundation
import Testing

@testable import MuseEQ

/// Moving one point must leave distant frequencies alone, however strong it is.
struct RoomTests {
    private static let rate = 48_000.0
    /// A click holds every frequency equally, so what comes out is the curve that was really played. It peaks at 0 dB.
    private let click = LoopSource(channels: [[1] + [Float](repeating: 0, count: 95_999)], sampleRate: rate)
    private let headphone: HeadphoneCurve? = try? HeadphoneCurve(headphone: "A", profile: "B", file: HeadphoneFile("""
        Preamp: -3.5 dB
        Filter 1: ON PK Fc 350 Hz Gain 3.5 dB Q 1.2
        Filter 2: ON PK Fc 1700 Hz Gain -1 dB Q 2
        Filter 3: ON PK Fc 3000 Hz Gain 2.9 dB Q 2
        Filter 4: ON PK Fc 6100 Hz Gain -7.4 dB Q 1.9
        Filter 5: ON PK Fc 8900 Hz Gain 6 dB Q 1.9
        Filter 6: ON PK Fc 14000 Hz Gain -11.5 dB Q 1.5
        """))

    private func played(_ render: LoopRender, at frequency: Double) -> Double {
        let samples = render[.full].audio.channels[0]
        var (re, im) = (0.0, 0.0)
        for (index, sample) in samples.enumerated() where sample != 0 {
            let angle = 2 * .pi * frequency * Double(index) / Self.rate
            re += Double(sample) * cos(angle)
            im += Double(sample) * sin(angle)
        }
        return 10 * log10(re * re + im * im)
    }

    @Test(arguments: [false, true])
    func aPointOnlyChangesItsOwnRange(withHeadphone: Bool) {
        let worn = withHeadphone ? headphone : nil
        let points: [(EQBand, far: Double)] = [
            (EQBand(shape: .lowShelf, frequency: 100, q: 0.7), 9_000), (EQBand(frequency: 71, q: 0.8), 9_000),
            (EQBand(frequency: 1_000, q: 2), 40), (EQBand(shape: .highShelf, frequency: 6_500, q: 0.7), 40),
        ]
        for (point, far) in points {
            let flat = played(LoopRender(click, bands: [point], headphone: worn, level: -12, matchesLoudness: false), at: far)
            for gain in [3.0, 6, 9, 12] {
                var band = point
                band.gain = gain
                let render = LoopRender(click, bands: [band], headphone: worn, level: -12, matchesLoudness: false)
                #expect(abs(played(render, at: far) - flat) < 0.15, "\(point.frequency) Hz at \(gain) dB")
                #expect(render.turnedDown == 0)
            }
        }
    }

    @Test func aFlatCurvePlaysAtTheSameLevelAsAnyOther() {
        let flat = LoopRender(click, bands: [], level: -12, matchesLoudness: false)
        let bass = LoopRender(click, bands: [EQBand(shape: .lowShelf, frequency: 100, gain: 3, q: 0.7)], level: -12, matchesLoudness: false)
        #expect(abs(played(flat, at: 9_000) + 12) < 0.01 && abs(played(bass, at: 9_000) + 12) < 0.05)
    }

    @Test func saysWhenEvenTheRoomIsNotEnough() {
        let tone = LoopSource(channels: [(0..<48_000).map { Float(0.9 * sin(2 * .pi * 60 * Double($0) / Self.rate)) }], sampleRate: Self.rate)
        let bands = [EQBand(shape: .lowShelf, frequency: 100, gain: 12, q: 0.7), EQBand(frequency: 60, gain: 12, q: 0.8)]
        let render = LoopRender(tone, bands: bands, level: -12, matchesLoudness: false)
        #expect(render.turnedDown > 5 && render.turnedDown < 12)
        #expect(vDSP.maximumMagnitude(render[.full].audio.channels[0]) <= 1)
    }
}
