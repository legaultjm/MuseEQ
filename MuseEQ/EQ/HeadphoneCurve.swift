import Foundation
import Observation

/// A correction for one headphone, which everything else is added to.
struct HeadphoneCurve: Codable, Equatable, Identifiable, Sendable {
    /// Marks its bands where they are mixed with the song's own.
    static let owner = "headphone"

    var id = UUID()
    var headphone: String
    var profile: String
    /// The level change its file asks for, in decibels.
    var preamp: Double
    var bands: [EQBand]

    var name: String { "\(headphone), \(profile)" }

    init(headphone: String, profile: String, file: HeadphoneFile) {
        self.headphone = headphone
        self.profile = profile
        preamp = file.preamp
        bands = file.bands.map { band in
            var band = band
            (band.lead, band.leadName) = (Self.owner, "Headphones")
            return band
        }
    }

    /// How far to lower everything, in decibels, so that the correction's own boosts cannot clip. Never higher than
    /// its file asks for. The song's EQ has no say in it: a level that followed the EQ would make every boost pull
    /// down all other frequencies.
    func level(sampleRate: Double) -> Double {
        let own = bands.filters(sampleRate: sampleRate)
        var most = 0.0
        for step in 0..<240 {
            let frequency = 20 * pow(1000, Double(step) / 239)
            guard frequency < sampleRate * 0.49 else { break }
            most = max(most, own.reduce(0) { $0 + $1.decibels(at: frequency, sampleRate: sampleRate) })
        }
        return min(preamp, -most)
    }
}

/// A headphone curve as written in a text file, in the format shared by AutoEq and Equalizer APO:
///
///     Preamp: -6.2 dB
///     Filter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70
struct HeadphoneFile: Equatable, Sendable {
    /// Why a file cannot be used. A curve that would come out wrong is refused rather than guessed at.
    struct Problem: LocalizedError, Equatable {
        let text: String
        var errorDescription: String? { text }
    }

    private(set) var preamp = 0.0
    private(set) var bands: [EQBand] = []

    static let mostBands = 40

    init(contentsOf url: URL) throws {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size < 1_000_000 else { throw Problem(text: "This file is too large to be an EQ curve.") }
        let data = try Data(contentsOf: url)
        let isWide = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        guard let text = isWide ? String(data: data, encoding: .utf16) : String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else { throw Problem(text: "This file is not readable text.") }
        try self.init(text)
    }

    init(_ text: String) throws {
        for (index, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces.union(["\u{FEFF}"]))
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let command = line.prefix { $0 != ":" }.trimmingCharacters(in: .whitespaces).lowercased()
            let words = line.dropFirst(command.count).drop { $0 == ":" || $0 == " " }
                .split(whereSeparator: \.isWhitespace).map { String($0) }
            if command == "preamp" {
                guard let value = words.first.flatMap(Self.number), abs(value) <= 40 else {
                    throw Problem(text: "Line \(index + 1): the preamp level is not a number MuseEQ can use.")
                }
                preamp += value
            } else if command == "filter" || command.hasPrefix("filter ") {
                if let band = try Self.band(words, line: index + 1) { bands.append(band) }
            } else if ["graphiceq", "convolution", "channel", "copy", "include"].contains(command) {
                throw Problem(text: command == "graphiceq"
                    ? "This is a graphic EQ file. Choose the parametric version of this curve, which AutoEq names “ParametricEQ”."
                    : "Line \(index + 1): MuseEQ cannot use “\(command)” in a headphone curve.")
            }
        }
        guard !bands.isEmpty else {
            throw Problem(text: "No EQ filters were found. MuseEQ reads parametric EQ text files from AutoEq or Equalizer APO.")
        }
        guard bands.count <= Self.mostBands else { throw Problem(text: "This curve has more than \(Self.mostBands) filters.") }
    }

    /// Reads one filter. Returns nil if it is turned off or changes nothing.
    private static func band(_ words: [String], line: Int) throws -> EQBand? {
        let words = words.map { $0.uppercased() }
        guard words.first != "OFF" else { return nil }
        guard words.first == "ON", words.count > 1 else { throw Problem(text: "Line \(line): this filter is not written in a way MuseEQ can read.") }
        if words[1] == "NONE" { return nil }
        let shape: EQBand.Shape
        switch words[1] {
        case "PK", "PEQ": shape = .peak
        case "LSC", "LSQ", "LS": shape = .lowShelf
        case "HSC", "HSQ", "HS": shape = .highShelf
        default: throw Problem(text: "Line \(line): MuseEQ cannot use the filter type “\(words[1])”. It reads peaks and shelves.")
        }
        func value(after name: String) -> Double? {
            words.firstIndex(of: name).flatMap { words.indices.contains($0 + 1) ? number(words[$0 + 1]) : nil }
        }
        guard let frequency = value(after: "FC"), (5...30_000).contains(frequency), let gain = value(after: "GAIN"), abs(gain) <= 40 else {
            throw Problem(text: "Line \(line): the frequency or gain is missing or out of range.")
        }
        guard let q = value(after: "Q"), (0.05...100).contains(q) else {
            throw Problem(text: "Line \(line): this filter has no usable Q, so its width is unknown.")
        }
        return gain == 0 ? nil : EQBand(shape: shape, frequency: frequency, gain: gain, q: q)
    }

    /// Some files use a comma as the decimal point.
    private static func number(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")).flatMap { $0.isFinite ? $0 : nil }
    }

    /// The headphone's name as AutoEq writes it into the file's name, or nothing.
    static func headphone(from url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        guard let end = name.range(of: "ParametricEQ", options: .caseInsensitive) else { return "" }
        return name[..<end.lowerBound].trimmingCharacters(in: .whitespaces.union(["-", "_"]))
    }
}

/// The headphone curves that have been imported. They are kept in one file, for every recording.
@MainActor
@Observable
final class HeadphoneLibrary {
    static let shared = HeadphoneLibrary()

    private(set) var curves: [HeadphoneCurve] = []
    @ObservationIgnored private let url: URL
    /// Set when the saved file could not be read, so that it is never overwritten.
    private(set) var problem: String?

    init(url: URL = .applicationSupportDirectory.appending(path: "MuseEQ/Headphones.json")) {
        self.url = url
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { curves = try JSONDecoder().decode([HeadphoneCurve].self, from: Data(contentsOf: url)) } catch {
            problem = "Your saved headphone curves could not be read. \(error.localizedDescription)"
        }
    }

    /// Whether this headphone already has a profile with this name.
    func has(_ headphone: String, _ profile: String) -> Bool {
        curves.contains {
            $0.headphone.localizedCaseInsensitiveCompare(headphone) == .orderedSame && $0.profile.localizedCaseInsensitiveCompare(profile) == .orderedSame
        }
    }

    func add(_ curve: HeadphoneCurve) throws {
        try save((curves + [curve]).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    func remove(_ curve: HeadphoneCurve) throws { try save(curves.filter { $0.id != curve.id }) }

    private func save(_ changed: [HeadphoneCurve]) throws {
        if let problem { throw HeadphoneFile.Problem(text: problem) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(changed).write(to: url, options: .atomic)
        curves = changed
    }
}
