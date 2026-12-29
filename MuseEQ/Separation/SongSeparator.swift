import AVFoundation
import Accelerate
import os

/// Finds the sounds in a whole recording and saves each one, lined up with the recording
/// sample for sample. The recording itself is only read.
enum SongSeparator {
    /// Everything is held in memory while working, so very long recordings are refused.
    static let longest: TimeInterval = 20 * 60

    enum Problem: LocalizedError {
        case tooLong, nothingFound
        var errorDescription: String? {
            switch self {
            case .tooLong: "This recording is longer than \(Int(longest / 60)) minutes, which is too long to analyze."
            case .nothingFound: "No separate elements were found in this recording."
            }
        }
    }

    static func run(
        _ url: URL, model file: URL = ModelFile.url, progress: @Sendable (Double) -> Void
    ) throws -> SongSounds {
        let input = try AVAudioFile(forReading: url)
        let rate = input.processingFormat.sampleRate, length = Int(input.length)
        guard Double(length) / rate <= longest else { throw Problem.tooLong }
        var original = try read(input)
        if original.count == 1 { original.append(original[0]) }
        let mix = try original.map { try resample($0, from: rate, to: SeparationModel.sampleRate) }
        let model = try SeparationModel(file: ModelFile(url: file))
        let tracks = try separate(mix, with: model, progress: { progress($0 * 0.9) })

        let song = power(mix)
        guard song > 0 else { throw Problem.nothingFound }
        var found = Dictionary(uniqueKeysWithValues: zip(model.sounds, tracks))
        if let voice = found["vocal"] {
            // The model can return these louder than they are in the song.
            for name in ["lead-vocal", "back-vocal"] {
                guard let part = found[name], part.power > voice.power else { continue }
                part.scale(by: min(1, max(0, voice.dot(part) / part.power)))
            }
        }
        let levels = found.mapValues { 10 * log10(max($0.power, 1e-20) / song) }
        var chosen = SongSounds.distinct(levels: levels) { a, b in
            guard let a = found[a], let b = found[b] else { return 0 }
            return a.dot(b) / max((a.power * b.power).squareRoot(), 1e-20)
        }
        let kit = chosen.map(\.track).filter(SongSounds.kitParts.contains)
        if chosen.contains(where: { $0.track == "drums" }), kit.contains("kick") {
            let rest = found["drums"]!.copy()
            kit.forEach { rest.subtract(found[$0]!) }
            if 10 * log10(max(rest.power, 1e-20) / song) > SongSounds.quietest {
                found["other-drums"] = rest
                chosen.append(("other-drums", "Other drums"))
            }
        }
        guard !chosen.isEmpty else { throw Problem.nothingFound }

        // Write to a temporary folder first, so an interrupted run never looks finished.
        let folder = SongSounds.folder(for: url)
        let draft = folder.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: draft)
        try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: draft) }
        let jobs = chosen.map { (id: $0.track, name: $0.name, track: found[$0.track]!) }
        let results = OSAllocatedUnfairLock(initialState: [Int: Result<SongSounds.Sound, any Error>]())
        DispatchQueue.concurrentPerform(iterations: jobs.count) { index in
            let job = jobs[index]
            let saved = Result {
                let shape = job.track.shape(rate: SeparationModel.sampleRate)
                let channels = try (0..<2).map {
                    try resample(job.track.channel($0), from: SeparationModel.sampleRate, to: rate, count: length)
                }
                try write(channels, rate: rate, to: draft.appending(path: "\(job.id).caf"))
                return SongSounds.Sound(
                    id: job.id, name: job.name, level: 10 * log10(job.track.power / song),
                    punch: 10 * log10(max(shape.punch, 1e-20) / song), strongest: shape.strongest)
            }
            results.withLock { $0[index] = saved }
        }
        let done = results.withLock { $0 }
        let sounds = try jobs.indices.map { try done[$0]!.get() }
        progress(1)
        let result = SongSounds(sounds: sounds)
        try JSONEncoder().encode(result).write(to: draft.appending(path: "sounds.json"))
        if FileManager.default.fileExists(atPath: folder.path) {
            _ = try FileManager.default.replaceItemAt(folder, withItemAt: draft)
        } else {
            try FileManager.default.moveItem(at: draft, to: folder)
        }
        return result
    }

    /// Works through overlapping 20-second chunks and blends them together.
    private static func separate(
        _ mix: [[Float]], with model: SeparationModel, progress: (Double) -> Void
    ) throws -> [Track] {
        let chunk = SeparationModel.chunk, hop = chunk / 2, fade = chunk / 10, count = mix[0].count
        let tracks = try model.sounds.map { _ in try Track(count: count) }
        let blend = (0..<chunk).map { max(1e-4, min(1, Float(min($0, chunk - 1 - $0)) / Float(fade - 1))) }
        var total = [Float](repeating: 0, count: count)
        let period = max(1, 2 * (count - 1))
        let starts = Array(stride(from: -hop, to: count, by: hop))
        for (step, start) in starts.enumerated() {
            try Task.checkCancellation()
            autoreleasepool {
                // Beyond either end, the model hears the song mirrored.
                let part = mix.map { channel in
                    (start..<(start + chunk)).map { i -> Float in
                        if i >= 0, i < count { return channel[i] }
                        let p = ((i % period) + period) % period
                        return channel[min(count - 1, p < count ? p : period - p)]
                    }
                }
                let song = max(0, start)..<min(count, start + chunk)
                model.separate(part) { sound, channels in
                    tracks[sound].add(channels, from: start, in: song, blend: blend)
                }
                for i in song { total[i] += blend[i - start] }
            }
            progress(Double(step + 1) / Double(starts.count))
        }
        DispatchQueue.concurrentPerform(iterations: tracks.count) { [total] in tracks[$0].divide(by: total) }
        return tracks
    }

    // MARK: Audio files

    static func read(_ file: AVAudioFile) throws -> [[Float]] {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else {
            throw CocoaError(.fileReadUnknown)
        }
        var channels = [[Float]](repeating: [], count: min(2, Int(file.processingFormat.channelCount)))
        for c in channels.indices { channels[c].reserveCapacity(Int(file.length)) }
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else {
                throw CocoaError(.fileReadCorruptFile)
            }
            for c in channels.indices {
                channels[c] += UnsafeBufferPointer(start: data[c], count: Int(buffer.frameLength))
            }
        }
        return channels
    }

    static func resample(_ x: [Float], from: Double, to: Double, count: Int? = nil) throws -> [Float] {
        let count = count ?? Int((Double(x.count) * to / from).rounded())
        guard from != to else {
            return x.count == count ? x : Array(x.prefix(count)) + [Float](repeating: 0, count: max(0, count - x.count))
        }
        guard let source = AVAudioFormat(standardFormatWithSampleRate: from, channels: 1),
            let target = AVAudioFormat(standardFormatWithSampleRate: to, channels: 1),
            let converter = AVAudioConverter(from: source, to: target),
            let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(max(1, x.count))),
            let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(count + 4096))
        else { throw CocoaError(.featureUnsupported) }
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        x.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
        input.frameLength = AVAudioFrameCount(x.count)
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input  // Used only during this call.
        var problem: NSError?
        converter.convert(to: output, error: &problem) { _, status in
            defer { pending = nil }
            status.pointee = pending == nil ? .endOfStream : .haveData
            return pending
        }
        if let problem { throw problem }
        let made = UnsafeBufferPointer(start: output.floatChannelData![0], count: min(count, Int(output.frameLength)))
        return Array(made) + [Float](repeating: 0, count: count - made.count)
    }

    static func write(_ channels: [[Float]], rate: Double, to url: URL) throws {
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: rate,
                AVNumberOfChannelsKey: channels.count, AVEncoderBitDepthHintKey: 24,
            ])
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else {
            throw CocoaError(.fileWriteUnknown)
        }
        for start in stride(from: 0, to: channels[0].count, by: 65_536) {
            let count = min(65_536, channels[0].count - start)
            for (c, channel) in channels.enumerated() {
                channel.withUnsafeBufferPointer {
                    buffer.floatChannelData![c].update(from: $0.baseAddress! + start, count: count)
                }
            }
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
        }
        file.close()
    }

    private static func power(_ channels: [[Float]]) -> Double {
        channels.reduce(0) { $0 + Double(vDSP.meanSquare($1)) } / Double(channels.count)
    }
}

/// One separated stereo sound for the whole song. The memory is only really used where there is sound.
/// Each track is changed by one thread at a time.
private final class Track: @unchecked Sendable {
    private let samples: UnsafeMutablePointer<Float>
    private let count: Int

    init(count: Int) throws {
        guard count > 0, let memory = calloc(count * 2, MemoryLayout<Float>.stride) else {
            throw CocoaError(.fileReadUnknown)
        }
        samples = memory.bindMemory(to: Float.self, capacity: count * 2)
        self.count = count
    }
    deinit { free(samples) }

    func channel(_ c: Int) -> [Float] { Array(UnsafeBufferPointer(start: samples + c * count, count: count)) }

    func add(_ channels: [[Float]], from start: Int, in range: Range<Int>, blend: [Float]) {
        for c in 0..<2 {
            let out = samples + c * count
            for i in range { out[i] += channels[c][i - start] * blend[i - start] }
        }
    }
    func divide(by total: [Float]) {
        for c in 0..<2 {
            let out = samples + c * count
            // Reading untouched memory costs nothing; writing to it would.
            for i in 0..<count where out[i] != 0 { out[i] /= total[i] }
        }
    }
    func scale(by gain: Double) { for i in 0..<(count * 2) { samples[i] *= Float(gain) } }

    func copy() -> Track {
        let new = try! Track(count: count)
        new.samples.update(from: samples, count: count * 2)
        return new
    }
    func subtract(_ other: Track) { for i in 0..<(count * 2) { samples[i] -= other.samples[i] } }

    func dot(_ other: Track) -> Double {
        // In blocks, so long songs do not lose precision.
        stride(from: 0, to: count * 2, by: 65_536).reduce(0.0) { sum, at in
            var part: Float = 0
            vDSP_dotpr(samples + at, 1, other.samples + at, 1, &part, vDSP_Length(min(65_536, count * 2 - at)))
            return sum + Double(part)
        } / Double(count * 2)
    }
    var power: Double { dot(self) }

    /// How strong its loudest moments are, and where its strongest ten seconds begin.
    func shape(rate: Double) -> (punch: Double, strongest: TimeInterval) {
        let block = Int(rate / 10)
        let levels = stride(from: 0, to: count, by: block).map { at -> Double in
            let size = min(block, count - at)
            var sum = 0.0
            for c in 0..<2 {
                var part: Float = 0
                vDSP_svesq(samples + c * count + at, 1, &part, vDSP_Length(size))
                sum += Double(part)
            }
            return sum / Double(2 * size)
        }
        let punch = levels.sorted()[Int(Double(levels.count - 1) * 0.95)]
        let window = min(100, levels.count)
        var sum = levels[..<window].reduce(0, +), best = sum, at = 0
        for i in window..<max(window, levels.count) {
            sum += levels[i] - levels[i - window]
            if sum > best { (best, at) = (sum, i - window + 1) }
        }
        return (punch, Double(at) / 10)
    }
}
