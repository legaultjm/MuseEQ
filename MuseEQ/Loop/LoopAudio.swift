import AVFoundation
import Accelerate

/// A section of a recording, prepared so its end runs into its start without a click.
struct LoopSource: Sendable {
    let channels: [[Float]]
    let sampleRate: Double

    /// Length of the blend at the join. Everything else is the untouched recording.
    static let joinDuration = 0.01

    init(channels: [[Float]], sampleRate: Double) {
        self.channels = channels
        self.sampleRate = sampleRate
    }

    init(url: URL, start: TimeInterval, length: TimeInterval) throws {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        let total = Int(file.length)
        let count = max(1, min(total, Int((length * rate).rounded())))
        let first = max(0, min(total - count, Int((start * rate).rounded())))
        let join = min(Int(Self.joinDuration * rate), count / 2)
        // Read a little extra on either side where the recording has it.
        let before = min(first, join)
        let after = before < join ? min(total - first - count, join) : 0

        file.framePosition = AVAudioFramePosition(first - before)
        let samples = try Self.read(file, frames: before + count + after)
        channels = samples.map {
            Self.joined($0, before: before, count: count, after: after, join: join)
        }
        sampleRate = rate
    }

    private static func read(_ file: AVAudioFile, frames: Int) throws -> [[Float]] {
        let channelCount = min(2, Int(file.processingFormat.channelCount))
        var channels = [[Float]](repeating: [], count: channelCount)
        let chunk = AVAudioFrameCount(65_536)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk)
        else { throw CocoaError(.fileReadUnknown) }
        var remaining = frames
        while remaining > 0 {
            try file.read(into: buffer, frameCount: min(chunk, AVAudioFrameCount(remaining)))
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else {
                throw CocoaError(.fileReadCorruptFile)
            }
            for channel in channels.indices {
                channels[channel] += UnsafeBufferPointer(
                    start: data[channel], count: Int(buffer.frameLength))
            }
            remaining -= Int(buffer.frameLength)
        }
        return channels
    }

    /// Blends the join using sound from just before the loop, or just after it if there is none.
    static func joined(
        _ samples: [Float], before: Int, count: Int, after: Int, join: Int
    ) -> [Float] {
        var loop = Array(samples[before..<(before + count)])
        if before == join {
            for i in 0..<join {
                let blend = Float(i + 1) / Float(join + 1)
                loop[count - join + i] += (samples[i] - loop[count - join + i]) * blend
            }
        } else if after == join {
            for i in 0..<join {
                let blend = Float(join - i) / Float(join + 1)
                loop[i] += (samples[before + count + i] - loop[i]) * blend
            }
        } else {
            // The loop is the whole recording, so dip to silence at the join instead.
            for i in 0..<join {
                let level = Float(i) / Float(join)
                loop[i] *= level
                loop[count - 1 - i] *= level
            }
        }
        return loop
    }
}

/// A finished version of the loop, ready to play as it is.
final class LoopAudio: Sendable {
    let channels: [[Float]]
    var frames: Int { channels.first?.count ?? 0 }

    init(channels: [[Float]]) { self.channels = channels }

    var peak: Float { Self.peak(channels) }
    static func peak(_ channels: [[Float]]) -> Float { channels.map { vDSP.maximumMagnitude($0) }.max() ?? 0 }

    /// Whether a sound hardly plays here. Separating a song leaves faint traces of sounds that are not there, and
    /// they are far below anything that can be heard in it.
    static func isFaint(_ sound: [[Float]], in song: [[Float]]) -> Bool { peak(sound) <= peak(song) * 0.01 }
}

/// Which EQ is heard.
enum Curve: Sendable, CaseIterable {
    /// The recording as it is.
    case none
    /// Only the bands made for the chosen lead and its parts.
    case source
    /// Every band.
    case full
}

/// Every version of a loop. They line up sample for sample, so switching is instant.
struct LoopRender: Sendable {
    struct Version: Sendable {
        let audio: LoopAudio
        /// Level change applied for a fair comparison, in decibels. Never above 0. Leaves out what all versions are
        /// lowered by.
        let level: Double
        /// Average change in character, in decibels, once loudness is matched.
        var difference = 0.0
    }

    /// Room kept above the loudest point of a recording, in decibels, for the song's boosts.
    static let room = 12.0

    /// How far to lower a recording to have that room. It is the same for the whole recording and every EQ, so moving
    /// a point only changes the frequencies around that point.
    static func level(for recording: URL) throws -> Double {
        let file = try AVAudioFile(forReading: recording)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 262_144) else { throw CocoaError(.fileReadUnknown) }
        var peak: Float = 0
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
            for channel in 0..<Int(buffer.format.channelCount) {
                peak = max(peak, vDSP.maximumMagnitude(UnsafeBufferPointer(start: data[channel], count: Int(buffer.frameLength))))
            }
        }
        return peak > 0 ? min(0, -room - 20 * log10(Double(peak))) : 0
    }

    /// How much more everything had to be turned down because the boosts are too strong even for that room, in decibels.
    let turnedDown: Double
    private let versions: [Curve: Version]
    subscript(curve: Curve) -> Version { versions[curve]! }

    /// `device` is the full curve as a device would play it, if one is chosen, with the headphone curve included.
    /// `deviceShift` is how much louder the device plays it overall, which is taken out again.
    /// Every version starts from the headphone curve, if one is in use, and is changed by `level` decibels.
    init(_ source: LoopSource, bands: [EQBand], leads: Set<SongSounds.Sound.ID> = [], device: [EQBand]? = nil, deviceShift: Double = 0,
        headphone: HeadphoneCurve? = nil, level: Double = 0,
        matchesLoudness: Bool
    ) {
        let rate = source.sampleRate
        let lowered = pow(10, (level + (headphone?.level(sampleRate: rate) ?? 0)) / 20)
        let base = headphone?.bands.filters(sampleRate: rate) ?? []
        let changes = bands.filters(sampleRate: rate)
        let all = device?.filters(sampleRate: rate) ?? base + changes
        let own = bands.filter { $0.lead.map(leads.contains) == true }.filters(sampleRate: rate)
        guard !all.isEmpty || !own.isEmpty || !base.isEmpty else {
            let untouched = Version(
                audio: LoopAudio(channels: lowered == 1 ? source.channels : source.channels.map { vDSP.multiply(Float(lowered), $0) }), level: 0)
            turnedDown = 0
            versions = [.none: untouched, .source: untouched, .full: untouched]
            return
        }
        let original = source.channels.map { vDSP.floatToDouble($0) }
        func processed(_ filters: [Biquad]) -> [[Double]] {
            filters.isEmpty ? original : original.map { FilterChain(filters)?.processLoop($0, sampleRate: rate) ?? $0 }
        }
        // The source curve is often the same as one of the others, so it is only worked out if not.
        var sounds: [Curve: [[Double]]] = [.none: processed(base), .full: processed(all)]
        let twin: Curve? = own.isEmpty ? Curve.none : device == nil && base + own == all ? .full : nil
        if twin == nil { sounds[.source] = processed(base + own) }
        if device != nil, deviceShift != 0 {
            sounds[.full] = sounds[.full]!.map { vDSP.multiply(pow(10, -deviceShift / 20), $0) }
        }

        var gains = sounds.mapValues { _ in 1.0 }
        if matchesLoudness {
            let powers = sounds.mapValues { Loudness.power($0, sampleRate: rate) }
            if let quietest = powers.values.min(), quietest > 0 {
                // Turn the louder ones down rather than the quieter ones up.
                gains = powers.mapValues { (quietest / $0).squareRoot() }
            }
        }
        // Only boosts beyond the room set aside get here. Turning everything down beats distortion, and the player says so.
        let peak = lowered * (sounds.filter { $0.key != .none || !base.isEmpty }
            .map { curve, channels in (channels.map { vDSP.maximumMagnitude($0) }.max() ?? 0) * gains[curve]! }.max() ?? 0)
        let headroom = min(1, 0.999 / max(peak, .leastNormalMagnitude))
        turnedDown = -20 * log10(headroom)
        let audibility = Audibility(source.channels, sampleRate: rate)
        var made: [Curve: Version] = [:]
        for (curve, channels) in sounds {
            let gain = gains[curve]! * headroom * lowered
            made[curve] = Version(
                audio: LoopAudio(channels: channels.map { vDSP.doubleToFloat(gain == 1 ? $0 : vDSP.multiply(gain, $0)) }),
                level: 20 * log10(gains[curve]!),
                difference: curve == .none ? 0 : audibility?.difference(curve == .full ? changes : own) ?? 0)
        }
        if let twin { made[.source] = made[twin] }
        versions = made
    }
}
