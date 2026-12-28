import AVFoundation
import os

/// Produces the repeating sound. Changes fade over a few milliseconds so they never click.
///
/// `render` runs on the real-time audio thread. The control side keeps every version alive until
/// the audio thread has moved on, so nothing is ever freed there.
final class LoopRenderer: @unchecked Sendable {
    private struct Voice {
        let audio: LoopAudio
        /// Versions of the same section share a number and stay in step with each other.
        let section: Int

        func matches(_ other: Voice?) -> Bool {
            audio === other?.audio && section == other?.section
        }
    }

    private struct State {
        var current: Voice?
        var incoming: Voice?
        var target: Voice?
        var position = 0
        var incomingPosition = 0
        /// Frames into the fade, or nil when not fading.
        var fade: Int?

        var isSettled: Bool {
            fade == nil && (target.map { $0.matches(current) } ?? (current == nil))
        }
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let fadeFrames: Int
    /// Used only by the control side.
    private var keepAlive: [LoopAudio] = []

    init(sampleRate: Double) { fadeFrames = max(1, Int(sampleRate * 0.015)) }

    /// Fades to a version of the loop, or to silence. Call from one thread only.
    func play(_ audio: LoopAudio?, section: Int) {
        let audio = audio.flatMap { $0.frames > 0 ? $0 : nil }
        if let audio, !keepAlive.contains(where: { $0 === audio }) { keepAlive.append(audio) }
        let inUse = state.withLockUnchecked { state -> [LoopAudio] in
            state.target = audio.map { Voice(audio: $0, section: section) }
            return [state.current, state.incoming, state.target].compactMap { $0?.audio }
        }
        keepAlive.removeAll { old in !inUse.contains { $0 === old } }
    }

    /// The frame that will play next, or nil when silent.
    var position: Int? { state.withLockUnchecked { $0.current == nil ? nil : $0.position } }
    var isSilent: Bool { state.withLockUnchecked { $0.isSettled && $0.current == nil } }

    func render(frames: Int, into outputs: [UnsafeMutablePointer<Float>]) {
        state.withLockUnchecked { state in
            var done = 0
            while done < frames {
                if state.fade == nil, !state.isSettled {
                    state.incoming = state.target
                    let inStep = state.incoming != nil && state.incoming?.section == state.current?.section
                    state.incomingPosition =
                        inStep ? state.position % (state.incoming?.audio.frames ?? 1) : 0
                    state.fade = 0
                }
                var count = frames - done
                if let audio = state.current?.audio { count = min(count, audio.frames - state.position) }
                if let fade = state.fade {
                    count = min(count, fadeFrames - fade)
                    if let audio = state.incoming?.audio {
                        count = min(count, audio.frames - state.incomingPosition)
                    }
                }
                for (channel, output) in outputs.enumerated() {
                    write(state, channel: channel, count: count, to: output + done)
                }
                advance(&state, by: count)
                done += count
            }
        }
    }

    private func write(
        _ state: State, channel: Int, count: Int, to output: UnsafeMutablePointer<Float>
    ) {
        output.update(repeating: 0, count: count)
        add(state.current, from: state.position, channel, count, output) { frame in
            state.fade.map { 1 - Float($0 + frame) / Float(fadeFrames) } ?? 1
        }
        if let fade = state.fade {
            add(state.incoming, from: state.incomingPosition, channel, count, output) { frame in
                Float(fade + frame) / Float(fadeFrames)
            }
        }
    }

    @inline(__always)
    private func add(
        _ voice: Voice?, from position: Int, _ channel: Int, _ count: Int,
        _ output: UnsafeMutablePointer<Float>, gain: (Int) -> Float
    ) {
        guard let channels = voice?.audio.channels else { return }
        // A mono recording plays on both sides.
        channels[min(channel, channels.count - 1)].withUnsafeBufferPointer { samples in
            for frame in 0..<count { output[frame] += samples[position + frame] * gain(frame) }
        }
    }

    private func advance(_ state: inout State, by count: Int) {
        if let audio = state.current?.audio {
            state.position = (state.position + count) % audio.frames
        }
        guard let fade = state.fade else { return }
        if let audio = state.incoming?.audio {
            state.incomingPosition = (state.incomingPosition + count) % audio.frames
        }
        if fade + count < fadeFrames {
            state.fade = fade + count
        } else {
            state.current = state.incoming
            state.position = state.incomingPosition
            state.incoming = nil
            state.fade = nil
        }
    }
}

/// Plays loops through the Mac's sound output.
@MainActor
final class LoopPlayer {
    private var engine: AVAudioEngine?
    private var renderer: LoopRenderer?
    private var sampleRate = 0.0
    private var restart: (() -> Void)?
    private var observer: (any NSObjectProtocol)?

    var position: TimeInterval? {
        renderer?.position.map { Double($0) / sampleRate }
    }

    func play(_ audio: LoopAudio, section: Int, sampleRate: Double) throws {
        if engine == nil || self.sampleRate != sampleRate {
            tearDown()
            try start(sampleRate: sampleRate)
        }
        renderer?.play(audio, section: section)
        // The engine stops itself when the sound output changes, so be ready to start again.
        restart = { [weak self] in
            self?.tearDown()
            try? self?.play(audio, section: section, sampleRate: sampleRate)
        }
    }

    func stop() {
        guard let engine, let renderer else { return }
        renderer.play(nil, section: 0)
        restart = nil
        self.engine = nil
        self.renderer = nil
        removeObserver()
        Task {
            // Let the fade finish, but never wait long if the device has gone away.
            for _ in 0..<20 where !renderer.isSilent { try? await Task.sleep(for: .milliseconds(10)) }
            engine.stop()
        }
    }

    private func start(sampleRate: Double) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw CocoaError(.featureUnsupported)
        }
        let renderer = LoopRenderer(sampleRate: sampleRate)
        let engine = AVAudioEngine()
        let node = Self.sourceNode(renderer, format: format)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try engine.start()
        self.engine = engine
        self.renderer = renderer
        self.sampleRate = sampleRate
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart?() }
        }
    }

    private func tearDown() {
        removeObserver()
        engine?.stop()
        engine = nil
        renderer = nil
    }

    private func removeObserver() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    /// Built outside the main actor because the block runs on the real-time audio thread.
    nonisolated static func sourceNode(
        _ renderer: LoopRenderer, format: AVAudioFormat
    ) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, buffers in
            let list = UnsafeMutableAudioBufferListPointer(buffers)
            renderer.render(
                frames: Int(frameCount),
                into: list.compactMap { $0.mData?.assumingMemoryBound(to: Float.self) })
            return noErr
        }
    }
}
