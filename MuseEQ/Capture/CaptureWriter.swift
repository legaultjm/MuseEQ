import Accelerate
import AudioToolbox
import Foundation
import os

struct CaptureStats: Equatable, Sendable {
    var frames: Int64 = 0
    /// Highest absolute sample value since the start.
    var peak: Float = 0
    /// Highest absolute sample value in the latest buffer.
    var level: Float = 0
    /// Frames skipped in the middle of sound, judged from jumps in the capture timestamps.
    /// Jumps next to silence are normal: the clock restarts when the output device has been idle.
    var missingFrames: Int64 = 0
    var writeError: OSStatus = noErr

    var isSilent: Bool { peak == 0 }
}

/// Writes captured buffers to a CAF file without changing the samples.
///
/// `append` is called on Core Audio's real-time thread. The file work happens on a thread owned
/// by ExtAudioFile, and the lock is otherwise held only to copy a few numbers.
final class CaptureWriter: @unchecked Sendable {
    let format: AudioStreamBasicDescription
    private let file: ExtAudioFileRef
    private let state = OSAllocatedUnfairLock(initialState: State())

    private struct State {
        var stats = CaptureStats()
        var nextSampleTime: Double?
        var isFinished = false
    }

    /// `format` must be 32-bit float PCM, which is what process taps deliver.
    init(url: URL, format: AudioStreamBasicDescription) throws {
        guard format.mFormatID == kAudioFormatLinearPCM,
            format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
            format.mBitsPerChannel == 32
        else { throw CoreAudioError(action: "use this audio format", status: kAudio_ParamError) }

        let bytesPerFrame = 4 * format.mChannelsPerFrame
        var fileFormat = AudioStreamBasicDescription(
            mSampleRate: format.mSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: format.mChannelsPerFrame,
            mBitsPerChannel: 32,
            mReserved: 0)
        var file: ExtAudioFileRef?
        try CoreAudioError.check(
            ExtAudioFileCreateWithURL(
                url as CFURL, kAudioFileCAFType, &fileFormat, nil,
                AudioFileFlags.eraseFile.rawValue, &file),
            "create the recording file")
        guard let file else {
            throw CoreAudioError(action: "create the recording file", status: kAudio_ParamError)
        }
        self.file = file
        self.format = format

        do {
            var clientFormat = format
            try CoreAudioError.check(
                ExtAudioFileSetProperty(
                    file, kExtAudioFileProperty_ClientDataFormat,
                    UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientFormat),
                "set the recording format")
            // Allocates the write buffer now, so the real-time thread never has to.
            try CoreAudioError.check(
                ExtAudioFileWriteAsync(file, 0, nil), "prepare the recording file")
        } catch {
            ExtAudioFileDispose(file)
            throw error
        }
    }

    var stats: CaptureStats { state.withLock { $0.stats } }

    func append(_ buffers: UnsafePointer<AudioBufferList>, sampleTime: Double?) {
        state.withLockUnchecked { state in
            guard !state.isFinished else { return }
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffers))
            guard let first = list.first, format.mBytesPerFrame > 0 else { return }
            let frames = first.mDataByteSize / format.mBytesPerFrame
            guard frames > 0 else { return }

            var level: Float = 0
            for buffer in list {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                var peak: Float = 0
                vDSP_maxmgv(data, 1, &peak, vDSP_Length(buffer.mDataByteSize / 4))
                level = max(level, peak)
            }

            if let sampleTime {
                if let expected = state.nextSampleTime, sampleTime - expected >= 1,
                    state.stats.level > 0, level > 0
                {
                    state.stats.missingFrames += Int64((sampleTime - expected).rounded())
                }
                state.nextSampleTime = sampleTime + Double(frames)
            }

            let status = ExtAudioFileWriteAsync(file, frames, buffers)
            if status == noErr {
                state.stats.frames += Int64(frames)
            } else if state.stats.writeError == noErr {
                state.stats.writeError = status
            }
            state.stats.level = level
            state.stats.peak = max(state.stats.peak, level)
        }
    }

    /// Flushes pending audio and closes the file. Safe to call more than once.
    @discardableResult
    func finish() -> CaptureStats {
        state.withLock { state in
            if !state.isFinished {
                state.isFinished = true
                let status = ExtAudioFileDispose(file)
                if state.stats.writeError == noErr { state.stats.writeError = status }
            }
            return state.stats
        }
    }

    deinit { finish() }
}
