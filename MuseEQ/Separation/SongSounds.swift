import Foundation

/// The separate sounds found in one recording, saved in a folder beside it.
struct SongSounds: Codable, Equatable, Sendable {
    struct Sound: Codable, Equatable, Identifiable, Sendable {
        /// The model's name for the track, which is also its file name.
        let id: String
        let name: String
        /// Average level, in decibels compared with the whole song.
        var level: Double
        /// Level at its loudest moments. A kick can lead a song although it is silent most of the time.
        var punch: Double
        /// Where its strongest ten seconds begin.
        var strongest: TimeInterval

        var prominence: Double { (level + punch) / 2 }
    }

    /// Something the listener hears as one thing. Drums and voices open into their parts.
    struct Entry: Equatable, Identifiable, Sendable {
        let sound: Sound
        var parts: [Sound] = []
        var id: String { sound.id }
        var name: String { sound.name }
        var prominence: Double { max(sound.prominence, parts.first?.prominence ?? sound.prominence) }
        var detail: String? {
            guard let first = parts.first else { return nil }
            return sound.id == "vocal" ? "Lead and backing" : "Led by the \(first.name.lowercased())"
        }
    }

    static let version = 1
    static let leadCount = 4
    /// A lead comes within this many decibels of the most prominent one.
    static let leadRange = 12.0
    var version = Self.version
    let sounds: [Sound]

    var leads: [Entry] {
        let entries = entries
        let strongest = entries.first?.prominence ?? 0
        return entries.prefix(Self.leadCount).filter { $0.prominence > strongest - Self.leadRange }
    }
    var others: [Entry] { Array(entries.dropFirst(leads.count)) }

    /// Most prominent first, with the drums as one entry and the voices as another.
    var entries: [Entry] {
        let ranked = sounds.sorted { $0.prominence > $1.prominence }
        let groups = [("drums", Self.drumParts), ("vocal", Self.voiceParts)].compactMap { whole, members in
            ranked.first { $0.id == whole }.map { whole in
                Entry(sound: whole, parts: ranked.filter { members.contains($0.id) })
            }
        }
        let grouped = Set(groups.flatMap { [$0.id] + $0.parts.map(\.id) })
        return (groups + ranked.filter { !grouped.contains($0.id) }.map { Entry(sound: $0) })
            .sorted { $0.prominence > $1.prominence }
    }

    /// The sounds to weigh a lead against: everything except the lead itself, its parts and its group.
    func others(than lead: Sound.ID) -> [Sound] {
        entries.flatMap { entry -> [Sound] in
            if entry.id == lead { return [] }
            if entry.parts.contains(where: { $0.id == lead }) { return entry.parts.filter { $0.id != lead } }
            return [entry.sound]
        }
    }

    // MARK: Files

    static func folder(for recording: URL) -> URL {
        recording.deletingPathExtension().appendingPathExtension("sounds")
    }
    static func file(_ sound: Sound.ID, for recording: URL) -> URL {
        folder(for: recording).appending(path: "\(sound).caf")
    }
    static func load(for recording: URL) -> SongSounds? {
        guard let data = try? Data(contentsOf: folder(for: recording).appending(path: "sounds.json")),
            let found = try? JSONDecoder().decode(SongSounds.self, from: data), found.version == version
        else { return nil }
        return found
    }

    // MARK: One sound, one name

    static let drumParts: Set = ["kick", "snare", "toms", "hh", "other-drums", "percussion", "congas"]
    static let voiceParts: Set = ["lead-vocal", "back-vocal"]
    /// Drums and percussion are heard as hits, not notes.
    static func isPitched(_ sound: Sound.ID) -> Bool { sound != "drums" && !drumParts.contains(sound) }
    /// The lowest note a sound can reach, where that is known. A guitar reaches D2 with its low string tuned down,
    /// and a deep voice C2. Anything lower in their tracks is rumble or bass left over from separating them.
    static func lowestNote(_ sound: Sound.ID) -> Int? {
        if sound == "guitar" || guitars.contains(sound) { return 38 }
        return sound == "vocal" || voiceParts.contains(sound) ? 36 : nil
    }
    /// How many notes the sound can play together.
    static func notesAtOnce(_ sound: Sound) -> Int {
        let group = sound.name == plainName(sound.id) && ["wind", "brass", "woodwind"].contains(sound.id)
        let single = ["bass", "double-bass", "wind", "vocal"].contains(sound.id) || voiceParts.contains(sound.id) || winds.contains(sound.id)
        return single && !group ? 1 : 4
    }
    /// The parts that make up the "drums" track, so what they leave over is the cymbals and the rest.
    static let kitParts = ["kick", "snare", "toms", "hh"]
    /// Sounds quieter than this compared with the song are left out.
    static let quietest = -25.0

    private static let winds = [
        "woodwind", "brass", "saxophone", "clarinet", "harmonica", "bassoon", "oboe", "flute", "trumpet",
        "trombone", "tuba", "french-horn",
    ]
    private static let keyboards = ["piano", "digital-piano", "organ", "harpsichord", "accordion", "synth"]
    private static let guitars = ["electric-guitar", "acoustic-guitar"]

    static func plainName(_ track: String) -> String {
        let name =
            switch track {
            case "hh": "hi-hat"
            case "vocal": "vocals"
            case "back-vocal": "backing vocals"
            default: track.replacing("_", with: " ").replacing("-", with: " ")
            }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// The model often returns one sound under several names. This keeps the fullest track of each,
    /// under its most specific name. `alike` is how closely two tracks match, from 0 to 1.
    static func distinct(
        levels: [String: Double], alike: (String, String) -> Double
    ) -> [(track: String, name: String)] {
        let heard = levels.filter { $0.value > quietest }
        let loudestFirst = heard.keys.sorted { heard[$0]! > heard[$1]! }
        var names = Dictionary(uniqueKeysWithValues: loudestFirst.map { ($0, plainName($0)) })
        var dropped: Set<String> = []

        for general in ["strings", "bowed_strings"] where heard[general] != nil {
            if loudestFirst.contains(where: { $0 != general && !dropped.contains($0) && alike(general, $0) > 0.9 }) {
                dropped.insert(general)
            }
        }
        for (family, members, match) in [("wind", winds, 0.0), ("keys", keyboards, 0.8), ("guitar", guitars, 0.8)]
        where heard[family] != nil {
            let same = loudestFirst.filter { members.contains($0) && (match == 0 || alike(family, $0) > match) }
            if let best = same.first(where: { $0 != "woodwind" && $0 != "brass" }) ?? same.first {
                names[family] = plainName(best)
            }
            dropped.formUnion(same)
        }
        if let bass = heard["bass"], let double = heard["double-bass"] {
            dropped.insert(bass < double ? "bass" : "double-bass")
        }
        if heard["vocal"] != nil, heard["lead-vocal"] == nil || heard["back-vocal"] == nil {
            dropped.formUnion(["lead-vocal", "back-vocal"])
        }
        return loudestFirst.filter { !dropped.contains($0) }.map { ($0, names[$0]!) }
    }
}
