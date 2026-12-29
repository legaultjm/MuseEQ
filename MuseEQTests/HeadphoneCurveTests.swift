import Foundation
import Testing

@testable import MuseEQ

struct HeadphoneCurveTests {
    static let text = """
        Preamp: -6.4 dB
        Filter 1: ON LSC Fc 105 Hz Gain 6.2 dB Q 0.70
        Filter 2: ON PK Fc 135 Hz Gain -3,1 dB Q 0.53
        Filter 3: OFF PK Fc 1290 Hz Gain -1.9 dB Q 2.07
        # a note
        Filter 4: ON HSC Fc 10000 Hz Gain -2.0 dB Q 0.70
        """
    private func curve(_ text: String = text) throws -> HeadphoneCurve {
        HeadphoneCurve(headphone: "HD 600", profile: "Harman", file: try HeadphoneFile(text))
    }
    private func tone(_ level: Double) -> LoopSource {
        LoopSource(channels: [(0..<48_000).map { Float(level * sin(2 * .pi * 60 * Double($0) / 48_000)) }], sampleRate: 48_000)
    }
    private func loudest(_ version: LoopRender.Version) -> Float { version.audio.channels[0].map(abs).max()! }

    @Test func readsTheCommonFormat() throws {
        for text in [Self.text, Self.text.replacingOccurrences(of: "\n", with: "\r\n"), "\u{FEFF}" + Self.text] {
            let file = try HeadphoneFile(text)
            #expect(file.preamp == -6.4 && file.bands.map(\.shape) == [.lowShelf, .peak, .highShelf])
            #expect(file.bands.map(\.gain) == [6.2, -3.1, -2] && file.bands.map(\.frequency) == [105, 135, 10_000] && file.bands[1].q == 0.53)
        }
    }

    @Test(arguments: [
        "", "hello", "GraphicEQ: 20 -1; 21 0", "Filter 1: ON HP Fc 20 Hz", "Filter: ON LSC 10.8 dB Fc 300 Hz Gain 5.0 dB",
        "Filter 1: ON PK Fc abc Hz Gain 2 dB Q 1", "Filter 1: ON PK Fc 100 Hz Gain nan dB Q 1", "Channel: L\nFilter 1: ON PK Fc 100 Hz Gain 2 dB Q 1",
        "Preamp: loud\nFilter 1: ON PK Fc 100 Hz Gain 2 dB Q 1",
    ])
    func refusesWhatItCannotReproduce(text: String) {
        #expect(throws: HeadphoneFile.Problem.self) { try HeadphoneFile(text) }
    }

    @Test func takesTheHeadphoneFromTheFileName() {
        #expect(HeadphoneFile.headphone(from: URL(filePath: "/a/Sennheiser HD 600 ParametricEQ.txt")) == "Sennheiser HD 600")
        #expect(HeadphoneFile.headphone(from: URL(filePath: "/a/notes.txt")) == "")
    }

    @Test func neverClips() throws {
        let curve = try curve()
        #expect(curve.level(sampleRate: 48_000) == -6.4)
        let boost = [EQBand(frequency: 60, gain: 6, q: 0.8)]
        // Nothing clips even at full scale, and no choice is turned down more than another.
        let render = LoopRender(tone(0.99), bands: boost, headphone: curve, matchesLoudness: false)
        #expect(Curve.allCases.allSatisfy { loudest(render[$0]) <= 1 && abs(render[$0].level) < 0.05 })
        #expect(loudest(render[.full]) > loudest(render[.none]) * 1.8)
    }

    @Test func everyChoiceStartsFromTheHeadphoneCurve() throws {
        let curve = try curve()
        let render = LoopRender(tone(0.1), bands: [], headphone: curve, matchesLoudness: false)
        let gain = curve.bands.filters(sampleRate: 48_000).reduce(curve.level(sampleRate: 48_000)) { $0 + $1.decibels(at: 60, sampleRate: 48_000) }
        for choice in Curve.allCases { #expect(abs(20 * log10(Double(loudest(render[choice])) / 0.1) - gain) < 0.05) }
    }

    @Test func aDeviceHoldsBothCurves() throws {
        let curve = try curve(), change = EQBand(frequency: 1900, gain: 4, q: 0.8, lead: "vocal", leadName: "Vocals")
        let fit = DeviceFit(EQBand.starting + [change] + curve.bands, on: .rme, sampleRate: 48_000)
        #expect(fit.usual < 0.5)
        let sources = fit.points.flatMap(\.sources).compactMap(\.lead)
        #expect(sources.contains("vocal") && sources.contains(HeadphoneCurve.owner))
    }

    /// The device's version may sit higher or lower as a whole, but it is heard and drawn at the same level.
    @Test func aDevicePlaysAtTheSameLevel() throws {
        let curve = try curve(), bands = [(57.0, 5.0), (220, 4), (320, 5), (810, -5), (1700, 5), (2900, 4), (8100, 6)].map {
            EQBand(frequency: $0.0, gain: $0.1, q: 0.8, lead: "vocal")
        }
        let fit = DeviceFit(EQBand.starting + bands + curve.bands, on: .rme, sampleRate: 48_000)
        #expect(!fit.isDirect && fit.tone <= fit.usual && fit.tone < 0.5)
        let ideal = LoopRender(tone(0.1), bands: bands, headphone: curve, matchesLoudness: false)
        let real = LoopRender(tone(0.1), bands: bands, device: fit.bands, deviceShift: fit.shift, headphone: curve, matchesLoudness: false)
        #expect(abs(20 * log10(Double(loudest(real[.full]) / loudest(ideal[.full])))) <= fit.largest + 0.1)
        #expect(loudest(real[.none]) == loudest(ideal[.none]))
    }

    @MainActor @Test func savedCurvesComeBack() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), url = folder.appending(path: "Headphones.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = HeadphoneLibrary(url: url), curve = try curve()
        try library.add(curve)
        #expect(library.has("hd 600", "HARMAN") && !library.has("HD 600", "Diffuse field"))
        #expect(HeadphoneLibrary(url: url).curves == [curve])
        try library.remove(curve)
        #expect(HeadphoneLibrary(url: url).curves.isEmpty)
        // A damaged file is reported and never overwritten.
        try Data("broken".utf8).write(to: url)
        let damaged = HeadphoneLibrary(url: url)
        #expect(damaged.problem != nil)
        #expect(throws: (any Error).self) { try damaged.add(curve) }
        #expect(try Data(contentsOf: url) == Data("broken".utf8))
    }
}
