import AVFoundation
import Accelerate

/// The outline of a whole recording, as peak levels from 0 to 1.
struct Waveform: Sendable {
    let peaks: [Float]

    init(url: URL, buckets: Int = 1000) throws {
        let file = try AVAudioFile(forReading: url)
        let perBucket = max(1, Int(file.length) / buckets)
        guard
            let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(perBucket))
        else { throw CocoaError(.fileReadUnknown) }
        var peaks: [Float] = []
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            var highest: Float = 0
            for channel in 0..<Int(file.processingFormat.channelCount) {
                var peak: Float = 0
                vDSP_maxmgv(data[channel], 1, &peak, vDSP_Length(buffer.frameLength))
                highest = max(highest, peak)
            }
            peaks.append(highest)
        }
        self.peaks = peaks
    }
}
