import Foundation

/// The full EQ written out for a device or another EQ app, with a page that says what it does and how to load it.
struct EQExport: Equatable, Sendable {
    struct File: Equatable, Sendable {
        let name: String
        let text: String
    }

    /// What the settings were made for.
    struct Context: Sendable {
        /// The name the recording was given, or when it was made.
        var title: String
        var start: TimeInterval
        var length: TimeInterval
        var sampleRate: Double
        /// The song's own points.
        var bands: [EQBand]
        var headphone: HeadphoneCurve?
        var date = Date.now

        /// Everything the full EQ is made of.
        var all: [EQBand] { bands + (headphone?.bands ?? []) }
    }

    let context: Context
    /// Nil for an app without limits.
    let fit: DeviceFit?
    /// From low to high, under the names the device has for them.
    let settings: [(name: String, band: EQBand, owners: [String])]
    /// How far everything has to be turned down so that no boost can clip, as zero or a negative number of decibels.
    let level: Double

    static func == (a: EQExport, b: EQExport) -> Bool { a.files == b.files }

    init(_ context: Context, on device: EQDevice?) {
        self.context = context
        let fit = device.map { DeviceFit(context.all, on: $0, sampleRate: context.sampleRate) }
        self.fit = fit
        func owners(_ bands: [EQBand]) -> [String] {
            bands.map { $0.leadName ?? "Whole song" }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        }
        settings = fit?.points.filter { $0.band.gain != 0 }.map { ($0.name, $0.band, owners($0.sources)) }
            ?? context.all.filter { $0.gain != 0 }.sorted { $0.frequency < $1.frequency }.enumerated().map { ("Filter \($0 + 1)", $1, owners([$1])) }
        level = Self.level(settings.map(\.band), sampleRate: context.sampleRate)
    }

    /// Rounded away from clipping, in the tenths that devices use.
    static func level(_ bands: [EQBand], sampleRate: Double) -> Double {
        let filters = bands.filters(sampleRate: sampleRate)
        // Narrow points can fall between two steps, so their own places are looked at too.
        let places = (0..<2000).map { 20 * pow(1000, Double($0) / 1999) } + bands.map(\.frequency)
        let most = places.filter { $0 < sampleRate * 0.49 }.map { place in
            filters.reduce(0) { $0 + $1.decibels(at: place, sampleRate: sampleRate) }
        }.max() ?? 0
        return most < 0.05 ? 0 : -(most * 10).rounded(.up) / 10
    }

    // MARK: Files

    /// A name that can be used for a file and a folder.
    static func safe(_ title: String) -> String {
        let name = title.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return name.isEmpty ? "Song" : String(name.prefix(80))
    }

    var folderName: String { "\(Self.safe(context.title)) EQ" + (fit.map { ", \($0.device.name)" } ?? "") }

    var files: [File] {
        let name = Self.safe(context.title)
        var files = [File(name: "\(name) ParametricEQ.txt", text: parametric), File(name: "\(name) Settings.md", text: page)]
        if let native { files.insert(native, at: 0) }
        return files
    }

    /// The file the device's own app opens.
    private var native: File? {
        let name = Self.safe(context.title)
        return switch fit?.device.format {
        case .fiio: File(name: "\(name) FiiO QX13.xml", text: fiio)
        case .rme: File(name: "\(name) RME.adieqpr", text: rme)
        case nil: nil
        }
    }

    /// Writes the files into a folder. Other files in it are left alone.
    func write(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in files { try Data(file.text.utf8).write(to: folder.appending(path: file.name), options: .atomic) }
    }

    /// The format shared by AutoEq and Equalizer APO.
    private var parametric: String {
        (["Preamp: \(Self.number(level, 1)) dB"] + settings.enumerated().map { index, item in
            let type = switch item.band.shape { case .lowShelf: "LSC"; case .peak: "PK"; case .highShelf: "HSC" }
            return "Filter \(index + 1): ON \(type) Fc \(Self.number(item.band.frequency, 0)) Hz Gain \(Self.number(item.band.gain, 1)) dB Q \(Self.number(item.band.q, 2))"
        }).joined(separator: "\n") + "\n"
    }

    /// Every band of the device in its own order. Unused ones are written as flat, because a band that is left out
    /// would keep whatever it was set to before.
    private func everyBand(_ device: EQDevice) -> [EQBand] {
        let places = [32.0, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16_000]
        return device.slots.enumerated().map { index, slot in
            fit?.points.first { $0.name == slot.name }?.band
                ?? slot.nearest(EQBand(shape: slot.shape, frequency: places[min(index, places.count - 1)], gain: 0, q: 1))
        }
    }

    /// The file that FiiO's web page exports and imports.
    private var fiio: String {
        let bands = fit.map { everyBand($0.device) } ?? []
        let list = bands.enumerated().map { index, band in
            let type = switch band.shape { case .peak: 0; case .lowShelf: 1; case .highShelf: 2 }
            return """
                        <eq index="\(index)">
                          <param name="type">\(type)</param>
                          <param name="freq">\(Self.number(band.frequency, 0))</param>
                          <param name="gain">\(Self.number(band.gain, 1))</param>
                          <param name="q">\(Self.number(band.q, 2))</param>
                        </eq>
                """
        }.joined(separator: "\n")
        return """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <FiiO_DSP model="QX13" version="0.0.1">
              <module name="EQ">
                <eqGroup>
                  <param name="masterGain">\(Self.number(level, 1))</param>
                  <eqList>
            \(list)
                  </eqList>
                </eqGroup>
              </module>
              <styleName>\(Self.escaped(context.title))</styleName>
              <description>\(Self.escaped("Made with MuseEQ" + (context.headphone.map { " for \($0.name)" } ?? "")))</description>
            </FiiO_DSP>

            """
    }

    /// One preset in the form ADI-2 Remote saves and loads.
    private var rme: String {
        let bands = fit.map { everyBand($0.device) } ?? []
        guard bands.count == 7 else { return "" }
        func line(_ name: String, _ value: Double) -> String { "\t\t<val e=\"\(name)\" v=\"\(Self.number(value, 2)),\"/>" }
        func three(_ name: String, _ band: EQBand) -> [String] {
            [line(name + "Gain", band.gain), line(name + "Freq", band.frequency), line(name + "Q", band.q)]
        }
        // Bands 1 and 5 can also be shelves. Zero makes them peaks.
        let points = [line("EQEnable", 1)] + (1...5).flatMap { number in
            (number == 1 || number == 5 ? [line("EQBand\(number)Type", 0)] : []) + three("EQBand\(number)", bands[number])
        }
        let shelves = [line("BassTrebleEn", 1)] + three("EQBass", bands[0]) + three("EQTreble", bands[6])
            + [line("DualEQ", 0), line("Load BT w. EQ", 1), line("EQ Preset Select", 0)]
        return (["<ADI-2DAC>", "\t<General>", "\t\t<val e=\"Version\" v=\"2\"/>", "\t</General>", "\t<EQPreset1Left>"] + points + shelves
            + ["\t</EQPreset1Left>", "\t<EQPreset1Right>"] + points + ["\t</EQPreset1Right>", "\t<PresetNames>"]
            + ["\t\t<val e=\"EQPresetName1\" v=\"\(Self.escaped(Self.short(context.title)))\"/>", "\t</PresetNames>", "</ADI-2DAC>"])
            .joined(separator: "\n") + "\n"
    }

    /// The unit's display has room for a short name in plain letters.
    private static func short(_ title: String) -> String {
        let plain = title.folding(options: .diacriticInsensitive, locale: nil).filter { $0.isASCII && !$0.isNewline }
        let name = plain.prefix(14).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "MuseEQ" : name
    }

    // MARK: The page

    private var page: String {
        var lines = ["# \(Self.plain(context.title))", ""]
        lines.append("Settings made with MuseEQ\(fit.map { " for the \($0.device.name)" } ?? "") on \(context.date.formatted(date: .long, time: .omitted)), "
            + "while listening to \(Self.clock(context.start)) to \(Self.clock(context.start + context.length)).")
        lines += ["", "## What it changes", ""]
        let changes = context.bands.filter { $0.gain != 0 }
        if changes.isEmpty { lines += ["The song's own EQ is flat.", ""] }
        let owners = changes.map { $0.leadName ?? "Whole song" }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        for owner in owners {
            lines += ["**\(Self.plain(owner))**", ""]
            for band in changes.filter({ ($0.leadName ?? "Whole song") == owner }).sorted(by: { $0.frequency < $1.frequency }) {
                let what = band.title ?? (band.shape == .peak ? (band.gain > 0 ? "Raise it" : "Lower it") : band.shortTitle)
                lines.append("- \(Self.plain(what)): \(LeadAdvice.signed(band.gain)) \(Self.place(band))")
            }
            lines.append("")
        }
        if !changes.isEmpty { lines += ["Each change was made for one element, but it affects everything that plays at those frequencies.", ""] }
        if let headphone = context.headphone {
            lines += ["**Headphone curve**", "", "The correction for \(Self.plain(headphone.name)) is included. Turn off any other correction for these headphones, or it is applied twice.", ""]
        }
        lines += ["## Settings", ""]
        if settings.isEmpty {
            lines += ["Everything is flat, so there is nothing to set.", ""]
        } else {
            lines += [levelLine, "", "| \(fit == nil ? "Filter" : "Band") | Type | Frequency | Gain | Q | For |", "|---|---|---|---|---|---|"]
            lines += settings.map { item in
                let type = switch item.band.shape { case .lowShelf: "Low shelf"; case .peak: "Peak"; case .highShelf: "High shelf" }
                return "| \(item.name.replacing("Filter ", with: "")) | \(type) | \(Self.number(item.band.frequency, 0)) Hz | \(LeadAdvice.signed(item.band.gain)) | "
                    + "\(Self.number(item.band.q, 2)) | \(item.owners.isEmpty ? "Fine adjustment" : item.owners.map(Self.plain).joined(separator: ", ")) |"
            }
            lines.append("")
        }
        if let fit {
            if !fit.isDirect {
                lines += ["The \(fit.device.name) cannot hold every change as its own point. These settings come as close as it can, and are "
                    + "\(Self.number(fit.largest, 1)) dB off at most, around \(LeadAdvice.hertz(fit.place)).", ""]
            }
            if fit.device.slots.count > settings.count { lines += ["Set every band that is not listed to 0 dB.", ""] }
        }
        return (lines + loading).joined(separator: "\n") + "\n"
    }

    private var levelLine: String {
        guard level < 0 else { return "Nothing is boosted, so the level can stay as it is." }
        let amount = "\(Self.number(-level, 1)) dB"
        return switch fit?.device.format {
        case .rme: "Keep the volume at least \(amount) below its maximum, so that the boosts cannot distort."
        case .fiio: "Global gain: **\(Self.number(level, 1)) dB**. It keeps the boosts from distorting."
        case nil: "Preamp: **\(Self.number(level, 1)) dB**. It keeps the boosts from distorting."
        }
    }

    private var loading: [String] {
        let name = Self.safe(context.title)
        switch fit?.device.format {
        case .fiio:
            return ["## Loading it on the QX13", "",
                "1. Connect the QX13 by USB and open fiiocontrol.fiio.com in Chrome, Edge or Opera. Safari cannot reach the device.",
                "2. Sign in with a FiiO account, open Personal and choose Import.",
                "3. Choose “\(name) FiiO QX13.xml” and save it.",
                "4. Apply it to the device, into one of its user presets. This replaces what that preset held.", "",
                "Without an account, type in the global gain and the bands above instead."]
        case .rme:
            return ["## Loading it on the ADI-2", "",
                "1. Open ADI-2 Remote and go to the EQ Preset Editor on the EQ Presets page.",
                "2. Click Load and choose “\(name) RME.adieqpr”. This does not change the unit yet.",
                "3. Compare the values with the table above, including Bass and Treble, which are set apart from the five bands.",
                "4. Check which preset number is selected, then click Store. This replaces that preset in the unit.", "",
                "The values can also be entered on the unit itself."]
        case nil:
            return ["## Loading it", "",
                "“\(name) ParametricEQ.txt” is in the format that AutoEq and Equalizer APO share. Many EQ apps can import it. In any other, type in the values above."]
        }
    }

    // MARK: Words

    private static func place(_ band: EQBand) -> String {
        switch band.shape {
        case .lowShelf: "below about \(LeadAdvice.hertz(band.frequency))"
        case .peak: "around \(LeadAdvice.hertz(band.frequency))"
        case .highShelf: "above about \(LeadAdvice.hertz(band.frequency))"
        }
    }

    private static func clock(_ seconds: TimeInterval) -> String { Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond)) }

    /// Always with a point, whatever the Mac's region uses, and never “-0”.
    static func number(_ value: Double, _ digits: Int) -> String {
        let text = String(format: "%.\(digits)f", value)
        return text.hasPrefix("-") && !text.contains { ("1"..."9").contains($0) } ? String(text.dropFirst()) : text
    }

    private static func escaped(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;").replacing("\"", with: "&quot;").replacing("'", with: "&apos;")
    }

    /// Text that Markdown shows as it is.
    private static func plain(_ text: String) -> String {
        text.reduce(into: "") { $0 += "\\`*_[]<>|#".contains($1) ? "\\\($1)" : $1.isNewline ? " " : "\($1)" }
    }
}
