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
}

/// Both versions of a loop. They line up sample for sample, so switching is instant.
struct LoopRender: Sendable {
    let noCurve: LoopAudio
    let fullCurve: LoopAudio
    /// Level changes applied for a fair comparison, in decibels. Never above 0.
    let noCurveLevel: Double
    let fullCurveLevel: Double

    init(_ source: LoopSource, bands: [EQBand], matchesLoudness: Bool) {
        let filters = bands.filters(sampleRate: source.sampleRate)
        guard !filters.isEmpty else {
            noCurve = LoopAudio(channels: source.channels)
            fullCurve = noCurve
            noCurveLevel = 0
            fullCurveLevel = 0
            return
        }
        let original = source.channels.map { vDSP.floatToDouble($0) }
        let processed = original.map {
            FilterChain(filters)?.processLoop($0, sampleRate: source.sampleRate) ?? $0
        }

        var before = 1.0
        var after = 1.0
        if matchesLoudness {
            let from = Loudness.power(original, sampleRate: source.sampleRate)
            let to = Loudness.power(processed, sampleRate: source.sampleRate)
            if from > 0, to > 0 {
                // Turn the louder one down rather than the quieter one up.
                let ratio = (from / to).squareRoot()
                if ratio < 1 { after = ratio } else { before = 1 / ratio }
            }
        }
        // If a boost would clip, turn both down equally so the comparison stays fair.
        let peak = processed.map { vDSP.maximumMagnitude($0) }.max() ?? 0
        let headroom = min(1, 0.999 / max(peak * after, .leastNormalMagnitude))
        before *= headroom
        after *= headroom

        noCurve = LoopAudio(channels: Self.scaled(original, by: before))
        fullCurve = LoopAudio(channels: Self.scaled(processed, by: after))
        noCurveLevel = 20 * log10(before)
        fullCurveLevel = 20 * log10(after)
    }

    private static func scaled(_ channels: [[Double]], by gain: Double) -> [[Float]] {
        channels.map { vDSP.doubleToFloat(gain == 1 ? $0 : vDSP.multiply(gain, $0)) }
    }
}
