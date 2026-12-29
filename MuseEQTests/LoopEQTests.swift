import AVFoundation
import Accelerate
import Testing

@testable import MuseEQ

struct LoopEQTests {
    private let bands = [
        EQBand(shape: .lowShelf, frequency: 90, gain: 5, q: 0.7),
        EQBand(frequency: 60, gain: -4, q: 6),
        EQBand(frequency: 300, gain: -6, q: 1.4),
        EQBand(frequency: 3000, gain: 4, q: 3),
        EQBand(shape: .highShelf, frequency: 9000, gain: -5, q: 0.7),
    ]

    private func tone(_ frequency: Double, rate: Double, count: Int, level: Double = 0.1) -> [Double] {
        (0..<count).map { level * sin(2 * .pi * frequency * Double($0) / rate) }
    }

    /// Plays tones through the real processing path and compares them with the drawn curve.
    @Test(arguments: [44100.0, 48000, 96000, 192000])
    func soundMatchesTheCurve(rate: Double) throws {
        let filters = bands.filters(sampleRate: rate)
        for frequency in [20.0, 45, 60, 90, 200, 300, 1000, 3000, 5000, 9000, 15000, 20000] {
            // One second holds a whole number of cycles, so the loop repeats exactly.
            let input = tone(frequency, rate: rate, count: Int(rate))
            let output = try #require(FilterChain(filters)).processLoop(input, sampleRate: rate)
            let measured = 10 * log10(vDSP.meanSquare(output) / vDSP.meanSquare(input))
            let drawn = filters.reduce(0) { $0 + $1.decibels(at: frequency, sampleRate: rate) }
            #expect(abs(measured - drawn) < 0.0001, "\(frequency) Hz: \(measured) vs \(drawn)")
        }
    }

    @Test func bandsReachTheirSetGain() {
        let peak = Biquad(EQBand(frequency: 1000, gain: 6, q: 2), sampleRate: 48000)
        #expect(abs(peak.decibels(at: 1000, sampleRate: 48000) - 6) < 1e-9)
        #expect(abs(peak.decibels(at: 20, sampleRate: 48000)) < 0.01)
        let low = Biquad(EQBand(shape: .lowShelf, frequency: 200, gain: -7, q: 0.7), sampleRate: 48000)
        #expect(abs(low.decibels(at: 1, sampleRate: 48000) + 7) < 0.01)
        #expect(abs(low.decibels(at: 20000, sampleRate: 48000)) < 0.01)
        let high = Biquad(EQBand(shape: .highShelf, frequency: 5000, gain: 3, q: 0.7), sampleRate: 48000)
        #expect(abs(high.decibels(at: 23900, sampleRate: 48000) - 3) < 0.01)
    }

    @Test func levelBandsLeaveTheSoundUntouched() {
        let noise = (0..<20_000).map { _ in Float.random(in: -1.2...1.2) }
        let render = LoopRender(
            LoopSource(channels: [noise, noise], sampleRate: 48000),
            bands: EQBand.starting, matchesLoudness: true)
        #expect(render[.full].audio.channels == [noise, noise])
        #expect(render[.none].audio === render[.full].audio)
    }

    /// The published reference: a 997 Hz full-scale sine in one channel measures -3.01 LKFS.
    @Test(arguments: [44100.0, 48000, 96000])
    func loudnessMatchesTheStandard(rate: Double) {
        let sine = tone(997, rate: rate, count: Int(rate), level: 1)
        let loudness = -0.691 + 10 * log10(Loudness.power([sine], sampleRate: rate))
        #expect(abs(loudness + 3.01) < 0.02)
    }

    @Test func matchedVersionsAreEquallyLoudAndNeverClip() {
        let noise = (0..<96_000).map { _ in Float.random(in: -0.9...0.9) }
        let source = LoopSource(channels: [noise], sampleRate: 48000)
        func loudness(_ audio: LoopAudio) -> Double {
            10 * log10(Loudness.power(audio.channels.map { vDSP.floatToDouble($0) }, sampleRate: 48000))
        }
        for gain in [9.0, -9] {
            let bands = [EQBand(frequency: 2000, gain: gain, q: 0.7)]
            let matched = LoopRender(source, bands: bands, matchesLoudness: true)
            #expect(abs(loudness(matched[.none].audio) - loudness(matched[.full].audio)) < 0.001)
            #expect(vDSP.maximumMagnitude(matched[.full].audio.channels[0]) <= 1)
            #expect(matched[.none].level <= 0 && matched[.full].level <= 0)

            let plain = LoopRender(source, bands: bands, matchesLoudness: false)
            #expect(plain[.none].level == plain[.full].level)
            let difference = loudness(plain[.full].audio) - loudness(plain[.none].audio)
            #expect(gain > 0 ? difference > 0.5 : difference < -0.5)
        }
    }

    // MARK: Loop join

    private func largestStep(_ samples: [Float]) -> Float {
        zip(samples, samples.dropFirst()).map { abs($0 - $1) }.max() ?? 0
    }

    /// A tone that does not fit the loop would click at the join unless it is blended.
    @Test(arguments: [0.0, 0.5, 2.0])
    func joinDoesNotClick(start: Double) throws {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let rate = 48000.0
        let samples = tone(100.37, rate: rate, count: 144_000, level: 0.5).map { Float($0) }
        try save([samples, samples], rate: rate, to: url)

        let source = try LoopSource(url: url, start: start, length: 1)
        #expect(source.channels.count == 2)
        #expect(source.channels[0].count == 48_000)
        let first = Int(start * rate)
        #expect(Array(source.channels[0][480..<47_520]) == Array(samples[(first + 480)..<(first + 47_520)]))

        let render = LoopRender(source, bands: bands, matchesLoudness: false)
        for audio in [render[.none].audio, render[.full].audio] {
            let loop = audio.channels[0]
            #expect(largestStep(loop + loop) < largestStep(Array(loop[1000..<47_000])) * 1.5)
        }
    }

    private func save(_ channels: [[Float]], rate: Double, to url: URL) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let count = AVAudioFrameCount(channels[0].count)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
        buffer.frameLength = count
        for (index, channel) in channels.enumerated() {
            buffer.floatChannelData?[index].update(from: channel, count: channel.count)
        }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    // MARK: Playback

    private func render(_ renderer: LoopRenderer, _ frames: Int) -> [Float] {
        var left = [Float](repeating: 9, count: frames)
        var right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                renderer.render(frames: frames, into: [l.baseAddress!, r.baseAddress!])
            }
        }
        #expect(left == right)
        return left
    }

    @Test func playsTheLoopExactlyAndSwitchesInStep() {
        // Each version names its own frames, so any slip in time shows up.
        let a = LoopAudio(channels: [(0..<5000).map { Float($0) }])
        let b = LoopAudio(channels: [(0..<5000).map { Float($0 + 10_000) }])
        let renderer = LoopRenderer(sampleRate: 48000)
        let fade = 720
        renderer.play(a, section: 1)
        _ = render(renderer, fade)
        #expect(render(renderer, 9000) == (0..<9000).map { Float(($0 + fade) % 5000) })

        renderer.play(b, section: 1)
        _ = render(renderer, fade)
        let next = 9000 + 2 * fade
        #expect(render(renderer, 512) == (0..<512).map { Float(($0 + next) % 5000 + 10_000) })

        // A new section starts from its beginning.
        renderer.play(a, section: 2)
        _ = render(renderer, fade)
        #expect(render(renderer, 100) == (0..<100).map { Float($0 + fade) })

        renderer.play(nil, section: 0)
        _ = render(renderer, fade)
        #expect(renderer.isSilent)
        #expect(render(renderer, 100) == [Float](repeating: 0, count: 100))
    }

    /// Runs the same node the app uses through Apple's audio engine, and compares every sample.
    @Test(arguments: [44100.0, 48000, 96000])
    func engineDeliversTheLoopUnchanged(rate: Double) throws {
        let left = (0..<10_007).map { _ in Float.random(in: -0.9...0.9) }
        let right = left.map { $0 * -0.5 }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let renderer = LoopRenderer(sampleRate: rate)
        renderer.play(LoopAudio(channels: [left, right]), section: 1)
        let engine = AVAudioEngine()
        let node = LoopPlayer.sourceNode(renderer, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try engine.start()
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        var output: [[Float]] = [[], []]
        for _ in 0..<100 {
            #expect(try engine.renderOffline(512, to: buffer) == .success)
            let data = try #require(buffer.floatChannelData)
            for channel in 0..<2 {
                output[channel] += UnsafeBufferPointer(start: data[channel], count: 512)
            }
        }
        // Skip the opening fade.
        let start = Int(rate * 0.015) + 1
        #expect((start..<51_200).allSatisfy { output[0][$0] == left[$0 % 10_007] })
        #expect((start..<51_200).allSatisfy { output[1][$0] == right[$0 % 10_007] })
    }

    @Test func rapidSwitchingDoesNotClick() {
        let samples = tone(100, rate: 48000, count: 48_000, level: 0.5).map { Float($0) }
        let loud = LoopAudio(channels: [samples])
        let quiet = LoopAudio(channels: [samples.map { $0 * 0.2 }])
        let renderer = LoopRenderer(sampleRate: 48000)
        var output: [Float] = []
        for index in 0..<200 {
            renderer.play(index % 7 == 6 ? nil : index % 2 == 0 ? loud : quiet, section: index / 20)
            output += render(renderer, 311)
        }
        #expect(largestStep(output) < 0.01)
    }
}

struct SourceCurveTests {
    private func tone(_ frequency: Double, _ level: Double) -> [Float] {
        (0..<48_000).map { Float(level * sin(2 * .pi * frequency * Double($0) / 48_000)) }
    }

    @Test func sourceCurveUsesOnlyTheLeadsBands() {
        let source = LoopSource(channels: [zip(tone(100, 0.1), tone(4_000, 0.1)).map(+)], sampleRate: 48_000)
        var kick = EQBand(frequency: 100, gain: 6)
        kick.lead = "kick"
        let bands = [kick, EQBand(frequency: 4_000, gain: -6)]
        func level(_ curve: Curve, _ frequency: Double) -> Double {
            let render = LoopRender(source, bands: bands, leads: ["kick"], matchesLoudness: false)
            let (x, reference) = (render[curve].audio.channels[0], tone(frequency, 1))
            return 20 * log10(abs(Double(zip(x, reference).reduce(0) { $0 + $1.0 * $1.1 })) / 24_000 / 0.1)
        }
        #expect(abs(level(.source, 100) - 6) < 0.1)
        #expect(abs(level(.source, 4_000)) < 0.1)
        #expect(abs(level(.full, 100) - 6) < 0.1)
        #expect(abs(level(.full, 4_000) + 6) < 0.1)
    }

    @Test func curvesThatAreTheSameShareTheirSound() {
        let source = LoopSource(channels: [tone(100, 0.1)], sampleRate: 48_000)
        var band = EQBand(frequency: 100, gain: 3)
        let unrelated = LoopRender(source, bands: [band], leads: ["kick"], matchesLoudness: true)
        #expect(unrelated[.source].audio === unrelated[.none].audio)
        band.lead = "kick"
        let own = LoopRender(source, bands: [band], leads: ["kick"], matchesLoudness: true)
        #expect(own[.source].audio === own[.full].audio)
    }

    @Test func earlierSettingsStillOpen() throws {
        let old = #"{"bands":[{"shape":"peak","gain":2,"frequency":250,"q":1,"id":"33F364C1-3AC8-414B-AF84-6A21C32E8594"}],"start":3,"matchesLoudness":true,"length":15}"#
        let settings = try JSONDecoder().decode(LoopSettings.self, from: Data(old.utf8))
        #expect(settings.bands[0].gain == 2 && settings.bands[0].lead == nil)
        #expect(settings.start == 3 && settings.length == 15)
        // On was only the old default. A choice made now is kept.
        #expect(!settings.matchesLoudness && !LoopSettings().matchesLoudness)
        var chosen = settings
        chosen.matchesLoudness = true
        #expect(try JSONDecoder().decode(LoopSettings.self, from: JSONEncoder().encode(chosen)) == chosen)
    }

    @Test func halfAsLoudIsHalfAsTall() {
        #expect(SourceSpectrum.height(0) == 1 && SourceSpectrum.height(SourceSpectrum.floor) == 0)
        #expect(abs(SourceSpectrum.height(-10) - 0.5) < 0.01 && abs(SourceSpectrum.height(-20) - 0.25) < 0.02)
    }
}

struct LeadAdviceTests {
    private let rate = 48_000.0

    private func tone(_ frequency: Double, _ level: Double, from start: Double = 0) -> [Float] {
        (0..<Int(rate * 10)).map {
            let t = Double($0) / rate
            return t < start ? 0 : Float(level * sin(2 * .pi * frequency * t))
        }
    }
    private func mix(_ sounds: [Float]...) -> [Float] { sounds.dropFirst().reduce(sounds[0]) { zip($0, $1).map(+) } }

    @Test func liftsWhereTheLeadIsClearAndNamesWhatCoversIt() throws {
        // The voice shares 300 Hz with a much stronger guitar, and has 2.5 kHz to itself.
        let voice = mix(tone(300, 0.1), tone(2_500, 0.1)), guitar = tone(300, 0.4)
        let advice = LeadAdvice(
            name: "vocals", lead: [voice], recording: [mix(voice, guitar)],
            others: [.init(name: "guitar", channels: [guitar])], sampleRate: rate, start: 0)
        let fuller = try #require(advice.moves.first { $0.title == "Make it fuller" })
        #expect(abs(log2(fuller.bands[0].frequency / 300)) < 0.6 && fuller.reason.contains("The guitar is stronger there"))
        let clearer = try #require(advice.moves.first { $0.title == "Make it clearer" })
        #expect(abs(log2(clearer.bands[0].frequency / 2_500)) < 0.6)
        #expect(advice.inTheWay.hasPrefix("The guitar covers them"))
        let cut = try #require(advice.moves.first { $0.bands[0].gain < 0 })
        #expect(cut.title == "Hold back the guitar" && abs(log2(cut.bands[0].frequency / 300)) < 0.6)
    }

    /// The same words sung low and high get different places, both gentle.
    @Test func placesChangesByTheNotesSung() throws {
        func sung(_ pitch: Double) throws -> (fuller: EQBand, clearer: EQBand) {
            let note = PlayedNotes.frequency(pitch)
            let parts = (1...24).filter { note * Double($0) < 7_000 }.map { tone(note * Double($0), 0.1 / Double($0).squareRoot()) }
            let voice = parts.dropFirst().reduce(parts[0]) { zip($0, $1).map(+) }
            let advice = LeadAdvice(
                name: "vocals", lead: [voice], recording: [mix(voice, tone(60, 0.1))],
                others: [.init(name: "bass", channels: [tone(60, 0.1)])],
                notes: PlayedNotes([voice], sampleRate: rate, atOnce: 1), sampleRate: rate, start: 0)
            return (
                try #require(advice.moves.first { $0.title == "Make it fuller" }).bands[0],
                try #require(advice.moves.first { $0.title == "Make it clearer" }).bands[0]
            )
        }
        let (low, high) = (try sung(47), try sung(69))
        #expect((110...190).contains(low.fuller.frequency) && (400...680).contains(high.fuller.frequency))
        #expect(high.clearer.frequency > low.clearer.frequency * 1.3)
        #expect([low.fuller, low.clearer, high.fuller, high.clearer].allSatisfy { $0.gain <= 6 && $0.q <= 0.8 })
    }

    @Test func neverLowersTheProtectedSound() {
        let bass = mix(tone(80, 0.2), tone(400, 0.05)), voice = tone(400, 0.4)
        let advice = LeadAdvice(
            name: "bass", lead: [bass], recording: [mix(bass, voice)],
            others: [.init(name: "vocals", channels: [voice], isProtected: true)], sampleRate: rate, start: 0)
        #expect(advice.moves.allSatisfy { $0.bands[0].gain > 0 })
    }

    @Test func noticesAnEntrance() {
        let sax = tone(600, 0.2, from: 4), bed = tone(100, 0.1)
        let advice = LeadAdvice(
            name: "saxophone", lead: [sax], recording: [mix(sax, bed)],
            others: [.init(name: "bass", channels: [bed])], sampleRate: rate, start: 60)
        #expect(advice.why.first?.contains("1:04") == true || advice.why.first?.contains("1:03") == true)
    }

    @Test func saysWhenTheLeadIsSilent() {
        let bed = tone(100, 0.1), silence = [Float](repeating: 0, count: bed.count)
        let advice = LeadAdvice(name: "piano", lead: [silence], recording: [bed], others: [], sampleRate: rate, start: 0)
        #expect(advice.why == ["The piano cannot be heard in this section. Move the loop to another part of the song."])
        #expect(advice.moves.isEmpty)
    }

    @Test func deepensASaxophoneAtItsOwnLowNotesAndHonk() throws {
        let sax = mix(tone(220, 0.08), tone(450, 0.05), tone(800, 0.12), tone(2_000, 0.05)), bass = tone(80, 0.1)
        func advice(_ name: String) -> LeadAdvice {
            LeadAdvice(
                name: name, lead: [sax], recording: [mix(sax, bass)],
                others: [.init(name: "bass", channels: [bass])], sampleRate: rate, start: 0)
        }
        let deeper = try #require(advice("saxophone").moves.first { $0.title == "Make it deeper" })
        #expect(deeper.bands.count == 2)
        #expect((200...330).contains(deeper.bands[0].frequency))
        #expect(abs(log2(deeper.bands[1].frequency / 800)) < 0.2)
        #expect(deeper.bands[1].gain == deeper.bands[0].gain / 2)
        #expect(!advice("piano").moves.contains { $0.bands.count > 1 })
    }

    /// Two sounds at the same pitch rise and fall together, so there is nothing honest to suggest.
    @Test func suggestsNothingWhenNothingWouldHelp() {
        let one = tone(440, 0.1), other = tone(440, 0.3)
        let advice = LeadAdvice(
            name: "piano", lead: [one], recording: [mix(one, other)],
            others: [.init(name: "organ", channels: [other])], sampleRate: rate, start: 0)
        #expect(advice.moves.isEmpty)
    }
}

struct AudibilityTests {
    /// Two tones with equal weight: lifting one is plain to hear, lifting both alike is only louder.
    @Test func matchingLoudnessTakesBackAnEvenLift() throws {
        let x = (0..<96_000).map { i in
            let t = Double(i) / 48_000
            return Float(0.1 * sin(2 * .pi * 200 * t) + 0.1 * sin(2 * .pi * 5_000 * t))
        }
        let audibility = try #require(Audibility([x], sampleRate: 48_000))
        func difference(_ bands: EQBand...) -> Double { audibility.difference(bands.filters(sampleRate: 48_000)) }
        #expect(difference() == 0)
        #expect(difference(EQBand(shape: .lowShelf, frequency: 1_000, gain: 6)) > 2)
        #expect(difference(EQBand(shape: .highShelf, frequency: 20, gain: 6, q: 0.7)) < 0.5)
    }
}

@MainActor
struct SuggestionTests {
    private let sax = SongSounds.Sound(id: "wind", name: "Saxophone", level: -3, punch: -2, strongest: 0)
    private let deeper = LeadAdvice.Move(
        title: "Make it deeper", reason: "",
        bands: [
            EQBand(frequency: 270, gain: 6, title: "Low notes"), EQBand(frequency: 810, gain: 3, title: "Honk"),
        ])

    @Test func addsAndRemovesBothPartsOfAChange() {
        let model = LoopModel()
        model.choose(sax, in: nil)
        #expect(!LoopModel.isTaken(deeper, in: model.leadBands))
        model.add(deeper)
        #expect(model.leadBands.map(\.title) == ["Low notes", "Honk"])
        #expect(model.leadBands.allSatisfy { $0.leadName == "Saxophone" })
        #expect(LoopModel.isTaken(deeper, in: model.leadBands))
        model.removeLeadBands()
        #expect(model.settings.bands == EQBand.starting)
    }

    @Test func addsNothingWhenOnlyOnePartWouldFit() {
        let model = LoopModel()
        model.settings.bands = (0..<LoopModel.maximumBands - 1).map { _ in EQBand(gain: 1) }
        model.choose(sax, in: nil)
        model.add(deeper)
        #expect(model.leadBands.isEmpty)
        #expect(model.problem != nil)
    }
}

struct PileUpTests {
    /// The boosts that made 11.47.48 sound dull.
    private let stacked = [
        EQBand(frequency: 360, gain: 4, q: 0.8), EQBand(frequency: 300, gain: 4, q: 1.2),
        EQBand(frequency: 80, gain: 6, q: 0.8), EQBand(frequency: 230, gain: 5.5, q: 0.8),
    ]

    @Test func findsBoostsThatAddUp() throws {
        let pile = try #require(PileUp(stacked, sampleRate: 48_000))
        #expect(abs(pile.total - 13) < 0.3)
        #expect((250...330).contains(pile.frequency))
        // The 80 Hz boost is too far away to be part of it.
        #expect(Set(pile.bands.map(\.frequency)) == [360, 300, 230])
    }

    @Test func leavesSeparateOrSingleChangesAlone() {
        #expect(PileUp([EQBand(frequency: 80, gain: 7), EQBand(frequency: 3_000, gain: 7)], sampleRate: 48_000) == nil)
        #expect(PileUp([EQBand(frequency: 80, gain: 12)], sampleRate: 48_000) == nil)
    }

    /// From "11.45.44": a strong vocal boost used to block the guitar's only suggestion.
    @Test func aCrowdedChangeStartsWeakerInsteadOfBeingBlocked() throws {
        let vocals = [EQBand(frequency: 162, gain: 7.5, q: 0.8)], guitar = [EQBand(frequency: 140, gain: 5.5, q: 0.8)]
        let fitted = PileUp.fitted(guitar, to: vocals, sampleRate: 48_000)
        #expect(fitted.count == 1 && (1...3).contains(fitted[0].gain) && fitted[0].frequency == 140)
        #expect(!PileUp.wouldForm(adding: fitted, to: vocals, sampleRate: 48_000))
        #expect(PileUp.fitted(guitar, to: EQBand.starting, sampleRate: 48_000) == guitar)
        // Even with no room left, there is always something to add.
        let full = [EQBand(frequency: 140, gain: 12, q: 0.8)]
        #expect(PileUp.fitted(guitar, to: full, sampleRate: 48_000)[0].gain >= 0.5)
    }

    @Test func onlyRefusesChangesThatStackTooHigh() {
        let body = [EQBand(frequency: 360, gain: 5.5, q: 0.8)]
        func refused(_ frequency: Double, _ gain: Double) -> Bool {
            PileUp.wouldForm(adding: [EQBand(frequency: frequency, gain: gain)], to: body, sampleRate: 48_000)
        }
        #expect(refused(300, 6))
        #expect(!refused(300, -6))
        #expect(!refused(3_000, 9))
        #expect(!PileUp.wouldForm(adding: [EQBand(gain: 11)], to: EQBand.starting, sampleRate: 48_000))
    }
}

struct SourceSpectrumTests {
    private func tone(_ frequency: Double, _ level: Double, from start: Double = 0) -> [Float] {
        (0..<480_000).map {
            let t = Double($0) / 48_000
            return t < start ? 0 : Float(level * sin(2 * .pi * frequency * t))
        }
    }

    @Test(arguments: [50.0, 440, 9_000])
    func peaksWhereTheSoundIs(frequency: Double) throws {
        let sound = tone(frequency, 0.1), song = zip(sound, tone(200, 1)).map(+)
        let spectrum = try #require(SourceSpectrum([sound], in: [song], sampleRate: 48_000))
        let peak = try #require(spectrum.points.max { $0.level < $1.level })
        #expect(abs(log2(peak.frequency / frequency)) < 0.1)
        // A tenth of the strength of the loudest sound is 20 dB lower.
        #expect(abs(peak.level + 20) < 1)
    }

    @Test func pausesDoNotLowerIt() throws {
        let song = tone(200, 1)
        func peak(_ sound: [Float]) throws -> Double {
            try #require(SourceSpectrum([sound], in: [song], sampleRate: 48_000)).points.map(\.level).max()!
        }
        #expect(abs(try peak(tone(440, 0.1)) - peak(tone(440, 0.1, from: 7))) < 1.5)
    }

    @Test func silenceHasNone() {
        #expect(SourceSpectrum([tone(440, 0)], in: [tone(200, 1)], sampleRate: 48_000) == nil)
    }
}

struct ShownStemTests {
    private func tone(_ frequency: Double, _ level: Double) -> [Float] {
        (0..<96_000).map { Float(level * sin(2 * .pi * frequency * Double($0) / 48_000)) }
    }

    @Test func sharesOneScale() throws {
        let loud = tone(400, 0.5), soft = tone(1_600, 0.05)
        let song = LoopSource(channels: [zip(loud, soft).map(+)], sampleRate: 48_000)
        let stems = ShownStem.together(
            [("a", "A", try #require(StemPicture([loud], of: nil, in: song))), ("b", "B", try #require(StemPicture([soft], of: nil, in: song)))],
            chosen: "b")
        let heights = stems.map { $0.sectionHeights.map(\.height).max()! }
        // Twenty decibels apart is about a quarter as loud.
        #expect(abs(heights[1] / heights[0] - 0.25) < 0.05)
        #expect(stems.map(\.isChosen) == [false, true])
    }

    @Test func onlyTheChosenSoundIsSolid() {
        let colors = StemColors(leads: ["vocal", "guitar"], bands: [], chosen: "vocal"), look = StemLook(chosen: "vocal")
        #expect(look.line("vocal", colors).style.dash.isEmpty && look.line("vocal", colors).color == colors["vocal"])
        #expect(!look.line("guitar", colors).style.dash.isEmpty && !look.line(nil, colors).style.dash.isEmpty)
        #expect(StemLook(chosen: nil).line("guitar", colors).style.dash.isEmpty)
    }

    @Test func colorsDoNotDependOnWhatIsChosen() {
        let leads = ["vocal", "guitar", "keys"]
        var band = EQBand()
        band.lead = "keys"
        let before = StemColors(leads: leads, bands: [], chosen: nil)
        let after = StemColors(leads: leads, bands: [band], chosen: "kick")
        #expect(leads.allSatisfy { before[$0] == after[$0] })
        #expect(Set((leads + ["kick"]).map { after[$0] }).count == 4 && after[nil] == .gray)
    }
}

struct LiveSpectrumTests {
    /// Low for the first half of the loop, high for the second.
    @Test func followsTheMusic() throws {
        let sound = (0..<480_000).map { i in
            let t = Double(i) / 48_000
            return Float(0.5 * sin(2 * .pi * (t < 5 ? 220 : 1_760) * t))
        }
        let live = try #require(LiveSpectrum([sound], in: [sound], sampleRate: 48_000))
        func strongest(_ time: Double) -> SourceSpectrum.Point { live.points(at: time).max { $0.level < $1.level }! }
        for (time, frequency) in [(0.5, 220.0), (4.8, 220), (5.2, 1_760), (9.5, 1_760)] {
            #expect(abs(log2(strongest(time).frequency / frequency)) < 0.1)
            #expect(strongest(time).level > -3 && strongest(time).level < 0.01)
        }
        // At the join, both ends of the loop are heard, and any time past the end is safe.
        #expect(live.points(at: 10.5).count == live.points(at: 0).count)
    }
}

/// The ear hears 800 and 1,250 Hz about equally well, so only level and timing differ here.
struct HeardSpectrumTests {
    private let rate = 48_000.0

    private func tone(_ frequency: Double, _ level: Double, when plays: (Double) -> Bool = { _ in true }) -> [Float] {
        (0..<480_000).map {
            let t = Double($0) / rate
            return plays(t) ? Float(level * sin(2 * .pi * frequency * t)) : 0
        }
    }
    private func mix(_ a: [Float], _ b: [Float]) -> [Float] { zip(a, b).map(+) }
    private func height(_ frequency: Double, _ heard: HeardSpectrum) -> Double {
        heard.points.filter { abs(log2($0.frequency / frequency)) < 0.1 }.map(\.height).max() ?? 0
    }

    @Test func tenDecibelsLessCountsAboutHalf() throws {
        let sound = mix(tone(800, 0.4) { $0 < 5 }, tone(1_250, 0.4 / pow(10, 0.5)) { $0 >= 5 })
        let heard = try #require(HeardSpectrum([sound], in: [sound], sampleRate: rate))
        #expect((0.4...0.6).contains(height(1_250, heard) / height(800, heard)))
    }

    /// Both pitches play for two seconds in all: one held, one in blips of 40 ms with gaps between.
    @Test(arguments: [(800.0, 1_250.0), (1_250, 800)])
    func heldNotesCountMoreThanBriefOnes(held: Double, brief: Double) throws {
        let sound = mix(
            tone(held, 0.3) { $0 < 2 },
            tone(brief, 0.3) { $0 >= 3 && $0 < 9 && ($0 - 3).truncatingRemainder(dividingBy: 0.12) < 0.04 })
        let heard = try #require(HeardSpectrum([sound], in: [sound], sampleRate: rate))
        let ratio = height(held, heard) / height(brief, heard)
        #expect(ratio > 1.2, "\(ratio)")
    }

    /// Equal bass notes used to differ by a third, depending on where they fell between measuring points.
    @Test func bassNotesAreMeasuredEvenly() throws {
        let heights = try [58.27, 61.74, 65.41, 69.3, 73.42, 77.78].map { note in
            let sound = mix(tone(note, 0.3) { $0 < 5 }, tone(1_000, 0.3) { $0 >= 5 })
            return height(note, try #require(HeardSpectrum([sound], in: [sound], sampleRate: rate)))
        }
        #expect(zip(heights, heights.dropFirst()).allSatisfy { $0 < $1 && $1 < $0 * 1.2 }, "\(heights)")
    }

    @Test func loudBassCoversTheNotesJustAboveIt() throws {
        func share(_ note: Double) throws -> Double {
            let sound = mix(tone(note, 0.05) { $0 < 5 }, tone(3_000, 0.05) { $0 >= 5 })
            let covered = try #require(HeardSpectrum([sound], in: [mix(sound, tone(100, 0.5))], sampleRate: rate))
            return height(note, covered) / height(note, try #require(HeardSpectrum([sound], in: [sound], sampleRate: rate)))
        }
        #expect(try share(200) < 0.4)
        #expect(try share(800) > 0.9)
    }

    @Test func coveredNotesCountLess() throws {
        let sound = mix(tone(400, 0.2) { $0 < 5 }, tone(1_200, 0.2) { $0 >= 5 })
        let heard = try #require(HeardSpectrum([sound], in: [mix(sound, tone(410, 1))], sampleRate: rate))
        #expect(height(400, heard) < 0.3 * height(1_200, heard))
    }

    /// A thump twice a second against a cymbal that rings all the time. Hitting half as often does not make it weaker.
    @Test func drumsCountByTheirHits() throws {
        func kick(every gap: Double, isDrum: Bool) throws -> Double {
            let sound = mix(tone(60, 0.5) { $0.truncatingRemainder(dividingBy: gap) < 0.12 }, tone(8_000, 0.05))
            return height(60, try #require(HeardSpectrum([sound], in: [sound], sampleRate: rate, isDrum: isDrum)))
        }
        let often = try kick(every: 0.5, isDrum: true), rarely = try kick(every: 0.75, isDrum: true)
        #expect(often > 0.5 && rarely > often * 0.8, "\(often) \(rarely)")
        #expect(try kick(every: 0.5, isDrum: false) < often / 2)
    }

    @Test func silenceHasNone() {
        #expect(HeardSpectrum([tone(400, 0)], in: [tone(400, 1)], sampleRate: rate) == nil)
    }
}

struct PlayedNotesTests {
    private let rate = 48_000.0

    /// Notes with falling overtones, each given as pitch, start and end.
    private func play(_ notes: [(Int, Double, Double)]) -> [Float] {
        var sound = [Float](repeating: 0, count: 480_000)
        for (pitch, start, end) in notes {
            let step = 2 * Double.pi * PlayedNotes.frequency(Double(pitch)) / rate
            for i in Int(start * rate)..<Int(end * rate) {
                let phase = step * Double(i)
                sound[i] += Float(0.1 * (sin(phase) + 0.6 * sin(2 * phase) + 0.35 * sin(3 * phase) + 0.2 * sin(4 * phase)))
            }
        }
        return sound
    }

    @Test func findsAMelodyAndWhenItPlays() throws {
        let found = try #require(PlayedNotes([play([(57, 0, 4), (64, 4.5, 6), (25, 7, 9)])], sampleRate: rate, atOnce: 1))
        #expect(found.notes.map(\.name) == ["C♯1", "A3", "E4"])
        let a = try #require(found.notes.first { $0.pitch == 57 })
        #expect(a.share == 1 && a.presence(at: 2) == 1 && a.presence(at: 5) == 0)
        #expect(abs(a.frequency - 220) < 0.01)
    }

    @Test func aChordDoesNotAddALowerNote() throws {
        let found = try #require(PlayedNotes([play([(60, 0, 5), (64, 0, 5), (67, 0, 5)])], sampleRate: rate, atOnce: 4))
        #expect(found.notes.map(\.name) == ["C4", "E4", "G4"])
    }

    /// A low voice: a faint note under loud overtones, as in "11.45.44".
    private func voice(_ pitch: (Double) -> Double) -> [Float] {
        var phase = 0.0
        return (0..<480_000).map { i in
            phase += 2 * Double.pi * PlayedNotes.frequency(pitch(Double(i) / rate)) / rate
            let parts = [0.1, 0.3, 0.8, 1, 0.5, 0.3]
            return Float(0.1 * parts.enumerated().reduce(0) { $0 + $1.element * sin(Double($1.offset + 1) * phase) })
        }
    }

    @Test func mostHeardPutsAVoiceAtTheNoteItSings() throws {
        let sound = voice { _ in 50 }
        let notes = try #require(PlayedNotes([sound], sampleRate: rate, atOnce: 1))
        #expect(notes.notes.map(\.name) == ["D3"])
        func tallest(_ notes: PlayedNotes?) throws -> Double {
            try #require(HeardSpectrum([sound], in: [sound], sampleRate: rate, notes: notes)).points.max { $0.height < $1.height }!.frequency
        }
        #expect(abs(log2(try tallest(notes) / 146.8)) < 0.02)
        // Judged one frequency at a time, an overtone would win.
        #expect(try tallest(nil) > 400)
    }

    @Test func followsASlideWithoutGaps() throws {
        // Up an octave in two seconds, so each semitone lasts a sixth of a second, then held.
        let found = try #require(PlayedNotes([voice { 45 + min(12, $0 * 6) }], sampleRate: rate, atOnce: 1))
        #expect(found.notes.map(\.pitch) == Array(45...57))
        #expect(stride(from: 0.1, to: 9.9, by: 0.05).allSatisfy { time in found.notes.contains { $0.presence(at: time) == 1 } })
    }

    @Test func silenceHasNoNotes() {
        #expect(PlayedNotes([[Float](repeating: 0, count: 480_000)], sampleRate: rate, atOnce: 1) == nil)
    }

    @Test func aGuitarHasNoNotesBelowItsRange() throws {
        // A2 with a rumble an octave and more below, as from another instrument.
        let sound = play([(45, 0, 6), (29, 6, 10)])
        let found = try #require(PlayedNotes([sound], sampleRate: rate, atOnce: 4, lowest: SongSounds.lowestNote("guitar")))
        #expect(found.notes.contains { $0.pitch == 45 } && found.notes.allSatisfy { $0.pitch >= 38 })
        #expect(SongSounds.lowestNote("bass") == nil)
    }

    @Test func drumsAreNotPitched() {
        #expect(!SongSounds.isPitched("drums") && !SongSounds.isPitched("kick") && SongSounds.isPitched("wind"))
    }
}
