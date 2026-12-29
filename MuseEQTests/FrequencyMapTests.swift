import Foundation
import Testing

@testable import MuseEQ

struct MapLayoutTests {
    @Test func cardsStayInOrderAndApart() {
        let places = MapLayout.cards([300, 310, 320, 700], width: 1000)
        #expect(places.allSatisfy { $0.row == 0 })
        for (one, next) in zip(places, places.dropFirst()) { #expect(next.x - one.x >= MapLayout.cardWidth) }
        #expect(places[0].x == 300 && places[3].x == 700)
    }

    @Test(arguments: [500.0, 640, 1000])
    func crowdedCardsNeverOverlapOrLeaveTheRow(width: Double) {
        // Everything at the top end, beside the treble shelf.
        let places = MapLayout.cards((0..<11).map { width - 20 + Double($0) }, width: width)
        for row in Set(places.map(\.row)) {
            let line = places.filter { $0.row == row }.map(\.x)
            for (one, next) in zip(line, line.dropFirst()) { #expect(next - one >= MapLayout.cardWidth) }
            #expect(line.first! >= MapLayout.cardWidth * 1.5 && line.last! <= width - MapLayout.cardWidth * 1.5)
        }
    }

    @Test func bracketsShareARowOnlyWhenTheyDoNotTouch() {
        // Drums low and high, bass under the drums, vocals across the top, and a sound that fits beside the bass.
        #expect(MapLayout.lanes([[50...200, 700...900], [90...180], [450...850], [250...400]], gap: 10) == [0, 1, 1, 0])
    }
}

struct MainRangeTests {
    private func points(_ height: (Double) -> Double) -> [(frequency: Double, height: Double)] {
        (0..<120).map { 20.6 * pow(2, Double($0) / 12) }.map { ($0, height($0)) }
    }

    @Test func aKitHasTwoRangesAndAVoiceOne() {
        let kit = StemPicture.mainRanges(points { (40...160).contains($0) || (4_000...14_000).contains($0) ? 0.8 : 0.03 })
        #expect(kit.count == 2 && kit[0].upperBound < 400 && kit[1].lowerBound > 2_000)
        let voice = StemPicture.mainRanges(points { (450...600).contains($0) || (1_400...5_000).contains($0) ? 0.8 : 0.03 })
        #expect(voice.count == 1)
        #expect(StemPicture.mainRanges(points { _ in 0 }).isEmpty)
    }
}

struct ShelfTests {
    @Test func earlierBandsKeepWhatWasChanged() {
        let old = [
            EQBand(shape: .lowShelf, frequency: 100, gain: 2, q: 0.7), EQBand(frequency: 250), EQBand(frequency: 1000, gain: -1),
            EQBand(frequency: 3400), EQBand(shape: .highShelf, frequency: 10_000, q: 0.7),
            EQBand(frequency: 250, lead: "kick", leadName: "Kick"),
        ]
        // Only the untouched 250 Hz band goes. The sound is the same.
        // The unused treble shelf moves to where it now starts.
        var treble = old[4]
        treble.frequency = 6_500
        #expect(old.withShelves == [old[0], old[2], old[3], treble, old[5]])
        for used in [EQBand(shape: .highShelf, frequency: 10_000, gain: 2, q: 0.7), EQBand(shape: .highShelf, frequency: 9_000, q: 0.7)] {
            #expect([used].withShelves.trebleShelf == used)
        }
        #expect(old.withShelves.filters(sampleRate: 48_000) == old.filters(sampleRate: 48_000))
        let bare = [EQBand(frequency: 400, gain: 3)].withShelves
        #expect(bare.count == 3 && bare.bassShelf != nil && bare.trebleShelf != nil)
        #expect(EQBand.starting.isStarting && !bare.isStarting)
    }

    @Test func shortTitlesFitACard() {
        func short(_ title: String) -> String { EQBand(title: title).shortTitle }
        #expect(short("Make it fuller") == "Fuller" && short("Give it more weight") == "Weight" && short("Let it sparkle") == "Sparkle")
        #expect(short("Bring it forward") == "Forward" && short("Hold back the electric guitar") == "Hold back" && short("Low notes") == "Low notes")
    }
}

@MainActor
struct LevelTests {
    private func sound(_ id: String, _ name: String, _ level: Double) -> SongSounds.Sound {
        .init(id: id, name: name, level: level, punch: level, strongest: 0)
    }
    private var song: SongSounds {
        SongSounds(sounds: [
            sound("drums", "Drums", -3), sound("kick", "Kick", -4), sound("snare", "Snare", -9), sound("bass", "Bass", -5),
        ])
    }
    private func move(_ title: String, _ frequency: Double) -> LeadAdvice.Move {
        .init(title: title, reason: "", bands: [EQBand(frequency: frequency, gain: 4, title: title)])
    }

    @Test func opensAGroupAndComesBack() {
        let model = LoopModel()
        model.use(song)
        model.choose(song.sounds[0])
        #expect(model.stemSounds.map(\.id) == ["drums", "bass"] && model.active?.id == "drums")
        model.setOpen(true)
        #expect(model.stemSounds.map(\.id) == ["kick", "snare"] && model.active == nil && model.lead?.id == "drums")
        model.choose(song.sounds[1])
        #expect(model.openGroup == "drums" && model.active?.id == "kick")
        model.setOpen(false)
        #expect(model.openGroup == nil && model.lead?.id == "drums")
        // Choosing a part directly opens its group, and any other sound closes it.
        model.choose(song.sounds[2])
        #expect(model.openGroup == "drums")
        model.choose(song.sounds[3])
        #expect(model.openGroup == nil)
    }

    @Test func aPartsPointsBelongToItsGroupToo() {
        let model = LoopModel()
        model.use(song)
        model.choose(song.sounds[1])
        model.add(move("Give it more weight", 80))
        model.choose(song.sounds[0])
        #expect(model.leadBands.count == 1 && model.ownSounds == ["drums", "kick", "snare"])
        model.add(move("Let it sparkle", 8_000))
        // For the kick, the kit's own point stays in view, but only the kick's counts as its curve.
        model.choose(song.sounds[1])
        #expect(model.shownPoints.map(\.frequency) == [80, 8_000] && model.leadBands.map(\.frequency) == [80])
        #expect(model.colors.owner("kick") == "kick" && model.colors.owner("bass") == nil)
        model.choose(nil)
        #expect(model.colors.owner("kick") == "drums" && model.colors["kick"] == model.colors["drums"])
    }

    @Test func aChosenElementPlaysAlone() {
        let model = LoopModel()
        model.use(song)
        #expect(!model.look.isAlone && model.everything == "All elements")
        model.choose(song.sounds[3])
        #expect(model.hearsAlone && model.look.isAlone)
        // Everything can be heard around it. Choosing it again, or another one, plays that alone.
        model.hearsAlone = false
        #expect(!model.look.isAlone && model.lead == song.sounds[3])
        model.choose(song.sounds[3])
        #expect(model.hearsAlone)
        model.hearsAlone = false
        model.choose(song.sounds[1])
        #expect(model.hearsAlone)
        model.choose(nil)
        #expect(!model.hearsAlone && LoopModel().everything == "Whole song")
    }

    @Test func aFourthPointIsRefusedWithAReason() {
        let model = LoopModel()
        model.use(song)
        model.choose(song.sounds[0])
        for frequency in [80.0, 1_000, 8_000] { model.add(move("Point \(frequency)", frequency)) }
        #expect(model.refusal(adding: 1)?.hasPrefix("Drums: 3 of 3 points used") == true)
        #expect(model.add(move("One more", 400)) == nil && model.leadBands.count == 3)
        // Another stem still has room, and the shelves can never be removed.
        model.choose(song.sounds[3])
        #expect(model.refusal(adding: 1) == nil)
        model.removeBand(model.settings.bands.bassShelf!.id)
        #expect(model.settings.bands.bassShelf != nil)
    }
}

struct BracketTests {
    /// Low for four seconds, high for four, then silent.
    private let stem: ShownStem = {
        let sound = (0..<480_000).map { i -> Float in
            let time = Double(i) / 48_000
            return time < 8 ? Float(0.3 * sin(2 * .pi * (time < 4 ? 200 : 3_000) * time)) : 0
        }
        let song = LoopSource(channels: [sound], sampleRate: 48_000)
        return ShownStem.together([("a", "A", StemPicture([sound], of: nil, in: song)!)], chosen: nil)[0]
    }()
    private func covers(_ ranges: [ClosedRange<Double>], _ frequency: Double) -> Bool { ranges.contains { $0.contains(frequency) } }

    @Test func theyFollowTheMusic() {
        let low = stem.ranges(in: .live, at: 2), high = stem.ranges(in: .live, at: 6)
        #expect(covers(low, 200) && !covers(low, 3_000) && covers(high, 3_000) && !covers(high, 200))
        #expect(stem.ranges(in: .live, at: 9).isEmpty)
        // Before it plays, the graph shows the whole section, so they do too.
        #expect(stem.ranges(in: .live) == stem.ranges(in: .section) && covers(stem.ranges(in: .section), 200) && covers(stem.ranges(in: .section), 3_000))
    }

    @Test func aQuietSoundHasTheSameBracket() {
        let loud = stem.sectionHeights, quiet = loud.map { ($0.frequency, $0.height * 0.1) }
        #expect(StemPicture.mainRanges(loud) == StemPicture.mainRanges(quiet) && StemPicture.mainRanges([]).isEmpty)
    }
}
