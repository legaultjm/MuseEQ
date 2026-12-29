import Accelerate
import Foundation

/// The notes a pitched sound plays in the loop.
///
/// Each note is a stack of overtones. At each moment this finds the stack that explains the most sound,
/// takes it away, and looks again, so it can find chords as well as single notes. A sound with one note at a
/// time is followed as a line instead, which keeps it in the right octave and through slides.
struct PlayedNotes: Equatable, Sendable {
    struct Note: Equatable, Identifiable, Sendable {
        /// MIDI number: 69 is A4.
        let pitch: Int
        let frequency: Double
        /// When it sounds, in seconds from the start of the loop.
        let times: [ClosedRange<Double>]
        /// Total time it sounds, compared with the note that sounds longest.
        let share: Double

        var id: Int { pitch }
        var name: String { PlayedNotes.name(pitch) }

        /// How strongly to show it at a moment: fully while it sounds, then fading briefly.
        func presence(at time: Double) -> Double {
            times.map { range in
                range.contains(time) ? 1 : time > range.upperBound ? max(0, 1 - (time - range.upperBound) / 0.25) : 0
            }.max() ?? 0
        }
    }

    let notes: [Note]

    static func name(_ pitch: Int) -> String {
        let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
        return "\(names[pitch % 12])\(pitch / 12 - 1)"
    }

    /// The lowest, middle and highest notes in hertz, leaving out the rarest tenth at each end.
    var spread: (low: Double, middle: Double, high: Double)? {
        let total = notes.reduce(0) { $0 + $1.share }
        guard total > 0 else { return nil }
        func reached(_ part: Double) -> Double {
            var sum = 0.0
            return notes.first { sum += $0.share; return sum >= total * part - 1e-9 }?.frequency ?? notes.last!.frequency
        }
        return (reached(0.1), reached(0.5), reached(0.9))
    }

    /// A range of notes in words, such as "from F♯2 to D3 (92 to 147 Hz)".
    static func words(_ low: Double, _ high: Double) -> String {
        func pitch(_ frequency: Double) -> Int { Int((69 + 12 * log2(frequency / 440)).rounded()) }
        if pitch(low) == pitch(high) { return "around \(name(pitch(low))) (\(Int(low.rounded())) Hz)" }
        return "from \(name(pitch(low))) to \(name(pitch(high))) (\(Int(low.rounded())) to \(Int(high.rounded())) Hz)"
    }

    static func frequency(_ pitch: Double) -> Double { 440 * pow(2, (pitch - 69) / 12) }

    private static let size = 8_192, hop = 1_024
    private static let stepsPerPitch = 4
    private static let overtones = 12
    /// How strong a note's own frequency must be beside its strongest overtone, as a root of the level.
    private static let ground: Float = 0.25
    /// Shorter than this is more likely a mistake than a note.
    private static let shortest = 0.09

    /// Follows a separated sound the way it is usually played.
    init?(_ channels: [[Float]], of sound: SongSounds.Sound, sampleRate: Double) {
        let (count, lowest) = (SongSounds.notesAtOnce(sound), SongSounds.lowestNote(sound.id))
        guard sound.id == "back-vocal" else {
            self.init(channels, sampleRate: sampleRate, atOnce: count, lowest: lowest)
            return
        }
        // Backing singers may share one line or sing a chord. Without a line, the quiet leftovers of other sounds
        // would be mistaken for one, so only the louder moments count.
        guard let found = PlayedNotes(channels, sampleRate: sampleRate, atOnce: 1, lowest: lowest, quietest: 0.01)
            ?? PlayedNotes(channels, sampleRate: sampleRate, atOnce: 3, lowest: lowest, quietest: 0.01)
        else { return nil }
        self = found
    }

    /// `quietest` is the energy a moment needs to count, compared with the loudest one.
    init?(_ sound: [[Float]], sampleRate: Double, atOnce: Int, lowest: Int? = nil, quietest: Float = 0.001) {
        guard let count = sound.first?.count, count > Self.size,
            let fft = vDSP.FFT(log2n: 13, radix: .radix2, ofType: DSPSplitComplex.self)
        else { return nil }
        // Only a sound with one note at a time can be followed below E1. Chords would add low notes nobody plays.
        let pitches = (lowest ?? (atOnce == 1 ? 23 : 28))...96
        var mono = sound[0]
        for channel in sound.dropFirst() { vDSP.add(mono, channel, result: &mono) }
        // Wrap the ends around, because the loop does.
        mono = mono.suffix(Self.size / 2) + mono + mono.prefix(Self.size / 2)
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: Self.size, isHalfWindow: false)
        let bin = sampleRate / Double(Self.size)

        let spectra = stride(from: 0, through: mono.count - Self.size, by: Self.hop).map { at -> [Float] in
            let frame = vDSP.multiply(mono[at..<(at + Self.size)], window)
            var real = [Float](repeating: 0, count: Self.size / 2), imaginary = real
            real.withUnsafeMutableBufferPointer { r in
                imaginary.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    frame.withUnsafeBytes {
                        vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(Self.size / 2))
                    }
                    fft.forward(input: split, output: &split)
                    r[0] = 0
                }
            }
            return vDSP.hypot(real, imaginary)
        }
        let energies = spectra.map { vDSP.sumOfSquares($0) }
        guard let loudest = energies.max(), loudest > 0 else { return nil }

        // For each step of pitch, where its overtones are and how much each one counts.
        let steps = (pitches.count - 1) * Self.stepsPerPitch + 1
        let stacks = (0..<steps).map { step -> [(place: Double, weight: Float)] in
            let base = Self.frequency(Double(pitches.lowerBound) + Double(step) / Double(Self.stepsPerPitch))
            return (1...Self.overtones).compactMap { n in
                let place = base * Double(n) / bin
                return place < Double(Self.size / 2 - 3) && base * Double(n) < 6_000
                    ? (place, Float(pow(0.86, Double(n - 1)))) : nil
            }
        }

        let seconds = Double(Self.hop) / sampleRate
        var active = [Int: [Int]]()
        if atOnce == 1 {
            var runs: [(pitch: Int, moments: [Int])] = []
            for moment in Self.line(spectra, isLoud: energies.map { $0 > loudest * quietest }, stacks: stacks, seconds: seconds) {
                let pitch = pitches.lowerBound + Int((moment.step / Double(Self.stepsPerPitch)).rounded())
                if let last = runs.last, last.pitch == pitch, moment.at - last.moments.last! <= 3 {
                    runs[runs.count - 1].moments.append(moment.at)
                } else {
                    runs.append((pitch, [moment.at]))
                }
            }
            // A blip of a moment or two belongs to the note beside it, or to none.
            for i in runs.indices where runs[i].moments.count < 3 {
                func isNear(_ j: Int) -> Bool {
                    guard runs.indices.contains(j), runs[j].moments.count >= 3 else { return false }
                    return min(abs(runs[j].moments.first! - runs[i].moments.last!), abs(runs[i].moments.first! - runs[j].moments.last!)) <= 3
                }
                guard let beside = [i - 1, i + 1].first(where: isNear) else { continue }
                active[runs[beside].pitch, default: []] += runs[i].moments
            }
            for run in runs where run.moments.count >= 3 { active[run.pitch, default: []] += run.moments }
            active = active.mapValues { $0.sorted() }
        }
        for (moment, spectrum) in spectra.enumerated() where atOnce > 1 && energies[moment] > loudest * quietest {
            // The root evens out loud and soft overtones.
            var left = spectrum.map { $0.squareRoot() }
            func peak(_ place: Double) -> Float {
                let k = Int(place.rounded())
                return max(left[k], place > Double(k) ? left[k + 1] * 0.8 : left[k - 1] * 0.8)
            }
            var first: Float = 0
            for _ in 0..<atOnce {
                var best = (step: -1, value: Float(0))
                for (step, stack) in stacks.enumerated() {
                    var value: Float = 0
                    var top: Float = 0
                    for part in stack {
                        let height = peak(part.place)
                        value += part.weight * height
                        top = max(top, height)
                    }
                    guard top > 0 else { continue }
                    // The notes of a chord are also overtones of a lower note that nobody plays, so the
                    // note's own frequency has to be there.
                    value *= min(1, peak(stack[0].place) / (top * Self.ground))
                    if value > best.value { best = (step, value) }
                }
                guard best.step >= 0 else { break }
                if first == 0 { first = best.value }
                guard best.value > first * 0.55 else { break }
                let stack = stacks[best.step]
                let exact = Double(pitches.lowerBound) + Double(best.step) / Double(Self.stepsPerPitch)
                active[Int(exact.rounded()), default: []].append(moment)
                for part in stack {
                    let k = Int(part.place.rounded())
                    for j in max(0, k - 2)...min(left.count - 1, k + 2) { left[j] *= 0.15 }
                }
            }
        }

        // Join moments into notes, over gaps of a single moment, and drop what is too short.
        let length = Double(count) / sampleRate
        let found = active.compactMap { pitch, moments -> (Int, [ClosedRange<Double>], Double)? in
            var runs: [(Int, Int)] = []
            for moment in moments {
                if let last = runs.last, moment - last.1 <= 2 { runs[runs.count - 1].1 = moment } else { runs.append((moment, moment)) }
            }
            let times = runs.filter { atOnce == 1 || Double($0.1 - $0.0 + 1) * seconds >= Self.shortest }
                .map { Double($0.0) * seconds...min(length, Double($0.1 + 1) * seconds) }
            return times.isEmpty ? nil : (pitch, times, times.reduce(0) { $0 + $1.upperBound - $1.lowerBound })
        }
        guard let longest = found.map(\.2).max() else { return nil }
        notes = found.map {
            Note(pitch: $0.0, frequency: Self.frequency(Double($0.0)), times: $0.1, share: $0.2 / longest)
        }.sorted { $0.pitch < $1.pitch }
    }

    /// Follows one note at a time. Each moment offers a few likely pitches, and the smoothest strong path through them wins.
    private static func line(
        _ spectra: [[Float]], isLoud: [Bool], stacks: [[(place: Double, weight: Float)]], seconds: Double
    ) -> [(at: Int, step: Double)] {
        struct Choice { let step: Int, score: Double; var total = 0.0, from = -1 }
        var phrases: [[(at: Int, choices: [Choice])]] = []
        for (moment, spectrum) in spectra.enumerated() where isLoud[moment] {
            let level = spectrum.map { $0.squareRoot() }
            func peak(_ place: Double) -> Float {
                let k = Int(place.rounded())
                return max(level[k], place > Double(k) ? level[k + 1] * 0.8 : level[k - 1] * 0.8)
            }
            let scores = stacks.map { stack -> Double in
                var value: Float = 0, top: Float = 0
                for part in stack {
                    let height = peak(part.place)
                    // Sound halfway between the overtones means the real note is an octave lower.
                    let between = peak(max(1, part.place - stack[0].place / 2))
                    value += part.weight * (height - 0.6 * between)
                    top = max(top, height)
                }
                return top > 0 ? Double(value * min(1, peak(stack[0].place) / (top * 0.12))) : 0
            }
            guard let best = scores.max(), best > 0, let step = scores.firstIndex(of: best) else { continue }
            // Breath and consonants have no overtones to follow.
            var tone: Float = 0
            var counted = -1
            for part in stacks[step] {
                let k = Int(part.place.rounded())
                for j in max(counted + 1, k - 2)...max(counted + 1, k + 2) where j < spectrum.count { tone += spectrum[j] * spectrum[j] }
                counted = max(counted + 1, k + 2)
            }
            guard tone > 0.4 * vDSP.sumOfSquares(spectrum) else { continue }
            let choices = scores.indices.filter { i in
                scores[i] > best * 0.5 && (i == 0 || scores[i] >= scores[i - 1]) && (i == scores.count - 1 || scores[i] > scores[i + 1])
            }.sorted { scores[$0] > scores[$1] }.prefix(6).map { Choice(step: $0, score: scores[$0] / best) }
            guard !choices.isEmpty else { continue }
            if let last = phrases.last?.last, moment - last.at <= 3 {
                phrases[phrases.count - 1].append((moment, choices))
            } else {
                phrases.append([(moment, choices)])
            }
        }

        var line: [(at: Int, step: Double)] = []
        for var phrase in phrases where Double(phrase.count) * seconds >= shortest {
            for i in phrase.indices {
                for c in phrase[i].choices.indices {
                    let here = phrase[i].choices[c]
                    guard i > 0 else { phrase[i].choices[c].total = here.score; continue }
                    // Jumping costs more the further it goes, up to a limit, so real leaps stay possible.
                    let best = phrase[i - 1].choices.enumerated().map { from, before in
                        (from, before.total - min(0.6, 0.05 * Double(abs(before.step - here.step)) / Double(stepsPerPitch)))
                    }.max { $0.1 < $1.1 }!
                    phrase[i].choices[c].from = best.0
                    phrase[i].choices[c].total = best.1 + here.score
                }
            }
            var c = phrase.last!.choices.indices.max { phrase.last!.choices[$0].total < phrase.last!.choices[$1].total }!
            var path: [(at: Int, step: Double)] = []
            for i in phrase.indices.reversed() {
                path.append((phrase[i].at, Double(phrase[i].choices[c].step)))
                c = phrase[i].choices[c].from
            }
            path.reverse()
            // The middle of five moments smooths vibrato and slides into the notes they pass between.
            line += path.indices.map { i in
                let near = path[max(0, i - 2)...min(path.count - 1, i + 2)].map(\.step).sorted()
                return (path[i].at, near[near.count / 2])
            }
        }
        return line
    }
}
