import AVFoundation
import Testing

@testable import MuseEQ

struct CaptureWriterTests {
    private let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")

    private func format(rate: Double, interleaved: Bool) -> AudioStreamBasicDescription {
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: interleaved)!
        return withExtendedLifetime(format) { format.streamDescription.pointee }
    }

    /// Feeds stereo frames in uneven chunks, as Core Audio does. `skipAt` leaves a gap in time.
    private func write(
        _ left: [Float], _ right: [Float], to writer: CaptureWriter, interleaved: Bool,
        skipAt: Int? = nil, skip: Int = 0
    ) {
        var position = 0
        var time = 1000.0
        while position < left.count {
            let count = min([512, 471, 1024][position % 3], left.count - position)
            if let skipAt, position >= skipAt, time == 1000 + Double(position) { time += Double(skip) }
            let range = position..<(position + count)
            var channels: [[Float]] =
                interleaved
                ? [zip(left[range], right[range]).flatMap { [$0, $1] }]
                : [Array(left[range]), Array(right[range])]
            let list = AudioBufferList.allocate(maximumBuffers: channels.count)
            defer { free(list.unsafeMutablePointer) }
            let copies = channels.indices.map { index -> UnsafeMutableBufferPointer<Float> in
                let copy = UnsafeMutableBufferPointer<Float>.allocate(capacity: channels[index].count)
                _ = copy.initialize(from: channels[index])
                list[index] = AudioBuffer(copy, numberOfChannels: interleaved ? 2 : 1)
                return copy
            }
            writer.append(list.unsafePointer, sampleTime: time)
            copies.forEach { $0.deallocate() }
            channels.removeAll()
            position += count
            time += Double(count)
            usleep(1000)
        }
    }

    private func noise(_ count: Int) -> [Float] {
        // Includes values above full scale, which must not be clipped.
        (0..<count).map { _ in Float.random(in: -1.5...1.5) }
    }

    @Test(arguments: [44100.0, 48000, 96000, 192000], [true, false])
    func savesSamplesUnchanged(rate: Double, interleaved: Bool) throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let left = noise(50_000), right = noise(50_000)
        let writer = try CaptureWriter(url: url, format: format(rate: rate, interleaved: interleaved))
        write(left, right, to: writer, interleaved: interleaved)
        let stats = writer.finish()

        #expect(stats.writeError == noErr)
        #expect(stats.missingFrames == 0)
        #expect(stats.frames == 50_000)

        let file = try AVAudioFile(forReading: url)
        #expect(file.fileFormat.sampleRate == rate)
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 60_000))
        try file.read(into: buffer)
        let saved = try #require(buffer.floatChannelData)
        #expect(Array(UnsafeBufferPointer(start: saved[0], count: Int(buffer.frameLength))) == left)
        #expect(Array(UnsafeBufferPointer(start: saved[1], count: Int(buffer.frameLength))) == right)
    }

    @Test func reportsSkippedAudio() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try CaptureWriter(url: url, format: format(rate: 48000, interleaved: true))
        write(noise(10_000), noise(10_000), to: writer, interleaved: true, skipAt: 4000, skip: 256)
        #expect(writer.finish().missingFrames == 256)
    }

    @Test func ignoresClockJumpsWhenIdle() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try CaptureWriter(url: url, format: format(rate: 48000, interleaved: true))
        let sound = [Float](repeating: 0, count: 6000) + noise(4000)
        write(sound, sound, to: writer, interleaved: true, skipAt: 3000, skip: 50_000)
        let stats = writer.finish()
        #expect(stats.missingFrames == 0)
        #expect(!stats.isSilent)
    }

    @Test @MainActor func explainsSilence() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try CaptureWriter(url: url, format: format(rate: 48000, interleaved: true))
        let silence = [Float](repeating: 0, count: 5000)
        write(silence, silence, to: writer, interleaved: true)
        let stats = writer.finish()
        #expect(stats.isSilent)
        #expect(RecorderModel.notice(for: stats, reason: nil)?.offersPrivacySettings == true)
    }

    @Test func rejectsOtherFormats() {
        var integers = format(rate: 48000, interleaved: true)
        integers.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
        #expect(throws: CoreAudioError.self) { try CaptureWriter(url: url, format: integers) }
    }
}
