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
        #expect(render.fullCurve.channels == [noise, noise])
        #expect(render.noCurve === render.fullCurve)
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
            #expect(abs(loudness(matched.noCurve) - loudness(matched.fullCurve)) < 0.001)
            #expect(vDSP.maximumMagnitude(matched.fullCurve.channels[0]) <= 1)
            #expect(matched.noCurveLevel <= 0 && matched.fullCurveLevel <= 0)

            let plain = LoopRender(source, bands: bands, matchesLoudness: false)
            #expect(plain.noCurveLevel == plain.fullCurveLevel)
            let difference = loudness(plain.fullCurve) - loudness(plain.noCurve)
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
        for audio in [render.noCurve, render.fullCurve] {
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
