import Foundation
import Testing

@testable import MuseEQ

struct EQExportTests {
    private func change(_ frequency: Double, _ gain: Double, _ q: Double, _ owner: String = "Vocals", _ title: String? = nil) -> EQBand {
        EQBand(frequency: frequency, gain: gain, q: q, lead: owner, leadName: owner, title: title)
    }
    private var bands: [EQBand] {
        var bands = EQBand.starting + [change(120, 5.5, 0.8, "Drums"), change(1900, 6, 0.85, "Vocals", "Make it clearer"), change(3400, -3.2, 2)]
        bands[0].gain = 4
        bands[1].gain = 2.5
        return bands
    }
    private func context(_ bands: [EQBand]? = nil, title: String = "Folsom | Live/1968: <A & B>", headphone: HeadphoneCurve? = nil) -> EQExport.Context {
        EQExport.Context(title: title, start: 30, length: 15, sampleRate: 48_000, bands: bands ?? self.bands, headphone: headphone)
    }
    private func curve(_ bands: [EQBand], _ frequency: Double) -> Double {
        bands.filters(sampleRate: 48_000).reduce(0) { $0 + $1.decibels(at: frequency, sampleRate: 48_000) }
    }
    private var places: [Double] { (0..<400).map { 20 * pow(1000, Double($0) / 399) } }
    private func text(_ export: EQExport, _ ending: String) throws -> String { try #require(export.files.first { $0.name.hasSuffix(ending) }).text }
    private func values(_ xml: String, _ path: String) throws -> [String] {
        try XMLDocument(xmlString: xml).nodes(forXPath: path).map { $0.stringValue ?? "" }
    }

    @Test func theTextFileReadsBackAsTheSameCurve() throws {
        let headphone = HeadphoneCurve(headphone: "HD 600", profile: "Harman", file: try HeadphoneFile(HeadphoneCurveTests.text))
        for context in [context(), context(headphone: headphone)] {
            let file = try HeadphoneFile(try text(EQExport(context, on: nil), "ParametricEQ.txt"))
            #expect(places.allSatisfy { abs(curve(file.bands, $0) - curve(context.all, $0)) < 0.05 })
            let most = places.map { curve(file.bands, $0) }.max()!
            #expect(file.preamp + most <= 0 && file.preamp + most > -0.2)
        }
    }

    @Test func theFiiOFileHoldsEveryBand() throws {
        let export = EQExport(context(), on: .fiio)
        let xml = try text(export, ".xml")
        let types = try values(xml, "//eq/param[@name='type']"), gains = try values(xml, "//eq/param[@name='gain']")
        let places = try values(xml, "//eq/param[@name='freq']"), qs = try values(xml, "//eq/param[@name='q']")
        #expect(types.count == 10 && gains.filter { $0 == "0.0" }.count == 5)
        let read = types.indices.map { i in
            EQBand(shape: types[i] == "1" ? .lowShelf : types[i] == "2" ? .highShelf : .peak, frequency: Double(places[i])!, gain: Double(gains[i])!, q: Double(qs[i])!)
        }
        #expect(self.places.allSatisfy { abs(curve(read, $0) - curve(bands, $0)) < 0.05 })
        #expect(read.allSatisfy { (0.25...8).contains($0.q) && $0.frequency.rounded() == $0.frequency })
        let gain = try #require(Double(try values(xml, "//param[@name='masterGain']")[0]))
        #expect(gain < 0 && self.places.allSatisfy { curve(read, $0) + gain <= 0 })
        #expect(try values(xml, "/FiiO_DSP/@model") == ["QX13"] && values(xml, "/FiiO_DSP/styleName") == [context().title])
    }

    @Test func theRMEFileHoldsBothSides() throws {
        let export = EQExport(context(), on: .rme)
        let xml = try text(export, ".adieqpr")
        func value(_ side: String, _ name: String) throws -> Double? {
            try values(xml, "//EQPreset1\(side)/val[@e='\(name)']/@v").first.flatMap { Double($0.dropLast()) }
        }
        func band(_ side: String, _ name: String, _ shape: EQBand.Shape = .peak) throws -> EQBand {
            EQBand(shape: shape, frequency: try #require(try value(side, name + "Freq")), gain: try #require(try value(side, name + "Gain")), q: try #require(try value(side, name + "Q")))
        }
        let shelves = [try band("Left", "EQBass", .lowShelf), try band("Left", "EQTreble", .highShelf)]
        let fit = try #require(export.fit)
        for side in ["Left", "Right"] {
            let points = try (1...5).map { try band(side, "EQBand\($0)") }
            #expect(places.allSatisfy { abs(curve(points + shelves, $0) - curve(fit.bands, $0)) < 0.02 })
            #expect(points.suffix(2).allSatisfy { $0.frequency >= 200 })
        }
        let name = try values(xml, "//PresetNames/val/@v")
        #expect(name.count == 1 && name[0].count <= 14)
    }

    @Test func thePageSaysWhatEachSettingIsFor() throws {
        let page = try text(EQExport(context(), on: .fiio), "Settings.md")
        for words in ["# Folsom \\| Live/1968: \\<A & B\\>", "0:30 to 0:45", "**Drums**", "Make it clearer: +6.0 dB around 1.9 kHz", "| Band 1 | Low shelf | 100 Hz | +4.0 dB | 0.70 | Whole song |", "Global gain: **-", "fiiocontrol.fiio.com"] {
            #expect(page.contains(words), "\(words)")
        }
        let headphone = HeadphoneCurve(headphone: "HD 600", profile: "Harman", file: try HeadphoneFile(HeadphoneCurveTests.text))
        #expect(try text(EQExport(context(headphone: headphone), on: .rme), "Settings.md").contains("applied twice"))
        #expect(try text(EQExport(context(EQBand.starting), on: nil), "Settings.md").contains("nothing to set"))
    }

    @Test func cutsNeedNoLoweringAndNarrowBoostsAreCaught() {
        #expect(EQExport.level([change(1000, -6, 1)], sampleRate: 48_000) == 0 && EQExport.number(-0.0, 1) == "0.0")
        #expect(EQExport.level([change(1003, 9, 10)], sampleRate: 48_000) == -9)
    }

    @Test func filesGoIntoTheirFolderAndLeaveOthersAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MuseEQ-export-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: folder.appending(path: "Notes.txt"))
        let export = EQExport(context(), on: .fiio)
        for _ in 1...2 { try export.write(to: folder) }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.count == 4 && names.contains("Notes.txt") && !export.folderName.contains("/"))
        #expect(EQExport.safe("../..") == "-" && EQExport.safe(" ") == "Song")
    }
}
