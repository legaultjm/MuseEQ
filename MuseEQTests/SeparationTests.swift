import AVFoundation
import Foundation
import Testing

@testable import MuseEQ

struct SeparationTests {
    private func sound(_ id: String, _ level: Double, _ punch: Double) -> SongSounds.Sound {
        .init(id: id, name: SongSounds.plainName(id), level: level, punch: punch, strongest: 0)
    }

    /// Levels and matches measured in the trial: one saxophone that the model named five ways.
    @Test func showsOneSoundUnderOneName() {
        let levels = [
            "wind": -3.1, "woodwind": -3.6, "saxophone": -4.0, "clarinet": -6.1, "harmonica": -6.7,
            "double-bass": -6.3, "strings": -6.3, "bowed_strings": -6.5, "bass": -11.6, "keys": -9.7,
            "piano": -9.7, "digital-piano": -13.4, "drums": -10.3, "cello": -40,
        ]
        let same: [Set<String>] = [
            ["strings", "double-bass"], ["bowed_strings", "double-bass"], ["keys", "piano"], ["keys", "digital-piano"],
        ]
        let found = SongSounds.distinct(levels: levels) { a, b in same.contains([a, b]) ? 0.97 : 0 }
        #expect(found.map(\.name) == ["Saxophone", "Double bass", "Piano", "Drums"])
        #expect(found.first?.track == "wind", "the fullest track is kept")
    }

    @Test func keepsVoicesApartOnlyWhenBothAreHeard() {
        func names(_ levels: [String: Double]) -> [String] {
            SongSounds.distinct(levels: levels) { _, _ in 1 }.map(\.name)
        }
        #expect(names(["vocal": -7, "back-vocal": -7.5, "lead-vocal": -33]) == ["Vocals"])
        #expect(Set(names(["vocal": 0, "lead-vocal": -1, "back-vocal": -5])) == ["Vocals", "Lead vocal", "Backing vocals"])
    }

    @Test func drumsAreOneLeadWithParts() {
        let song = SongSounds(sounds: [
            sound("vocal", -3, 0), sound("keys", -12, -6), sound("drums", -11, -4), sound("kick", -13, -3),
            sound("toms", -16, -8), sound("bass", -10, -5), sound("cello", -19, -12),
        ])
        #expect(song.leads.map(\.id) == ["vocal", "drums", "bass", "keys"])
        #expect(song.leads[1].parts.map(\.id) == ["kick", "toms"])
        #expect(song.leads[1].detail == "Led by the kick")
        #expect(song.others.map(\.id) == ["cello"])
    }

    @Test func voicesAreOneLeadWithParts() {
        let song = SongSounds(sounds: [
            sound("vocal", -3, 1), sound("back-vocal", -14, -5), sound("lead-vocal", -3, 1), sound("guitar", -10, -8),
        ])
        #expect(song.leads.map(\.id) == ["vocal", "guitar"])
        #expect(song.leads[0].parts.map(\.id) == ["lead-vocal", "back-vocal"])
    }

    @Test func faintSoundsAreNotLeads() {
        let song = SongSounds(sounds: [sound("guitar", -4, 1), sound("bass", -21, -15)])
        #expect(song.leads.map(\.id) == ["guitar"])
        #expect(song.others.map(\.id) == ["bass"])
    }

    @Test func spectrumRebuildsTheSound() {
        let n = 20_480
        var seed = SystemRandomNumberGenerator()
        let x = (0..<n).map { _ in Float.random(in: -1...1, using: &seed) }
        let frames = Spectrum.frames(n), row = Spectrum.bins * 2
        var out = [Float](repeating: 0, count: frames * row)
        let spectrum = Spectrum()
        out.withUnsafeMutableBufferPointer { spectrum.forward(x, into: $0.baseAddress!, stride: 2, rowStride: row) }
        let y = spectrum.inverse(count: n) { t, k in (out[t * row + 2 * k], out[t * row + 2 * k + 1]) }
        #expect(zip(x, y).allSatisfy { abs($0 - $1) < 1e-4 })
    }

    /// Separated sounds must line up with the recording, or switching between them would jump.
    @Test(arguments: [48_000.0, 96_000.0]) func resamplingKeepsTiming(rate: Double) throws {
        let n = Int(rate)
        let x = (0..<n).map { i -> Float in
            let t = Double(i) / rate
            return Float(0.4 * sin(2 * .pi * 997 * t) + 0.3 * sin(2 * .pi * 5_003 * t))
        }
        let there = try SongSeparator.resample(x, from: rate, to: 44_100)
        #expect(there.count == 44_100)
        let back = try SongSeparator.resample(there, from: 44_100, to: rate, count: n)
        #expect(back.count == n)
        let middle = (n / 10)..<(n * 9 / 10)
        #expect(middle.allSatisfy { abs(x[$0] - back[$0]) < 1e-3 })
    }

    @Test func savedSoundsKeepTheirLength() throws {
        let url = URL.temporaryDirectory.appending(path: "\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let x = (0..<100_003).map { Float(sin(Double($0) / 20)) / 2 }
        try SongSeparator.write([x, x], rate: 48_000, to: url)
        let y = try SongSeparator.read(AVAudioFile(forReading: url))
        #expect(y.count == 2 && y[0].count == x.count)
        #expect(zip(x, y[0]).allSatisfy { abs($0 - $1) < 1e-6 })
    }

    @Test func missingModelIsExplained() {
        #expect(throws: ModelFile.Problem.missing) { try ModelFile(url: URL(filePath: "/nowhere/model")) }
    }
}
