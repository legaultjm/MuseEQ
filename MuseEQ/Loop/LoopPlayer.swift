import AVFoundation
import Accelerate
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
        /// What has gone out since it was last asked about.
        var sent = Sent()

        var isSettled: Bool {
            fade == nil && (target.map { $0.matches(current) } ?? (current == nil))
        }
    }

    struct Sent: Equatable {
        var frames = 0
        var peak: Float = 0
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
    /// What has gone out since the last call.
    func takeSent() -> Sent {
        state.withLockUnchecked { state in
            defer { state.sent = Sent() }
            return state.sent
        }
    }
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
            state.sent.frames += frames
            for output in outputs {
                var peak: Float = 0
                vDSP_maxmgv(output, 1, &peak, vDSP_Length(frames))
                state.sent.peak = max(state.sent.peak, peak)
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

/// Something that keeps asking a renderer for sound until it is stopped.
@MainActor protocol SoundOutput: AnyObject {
    func stop()
}

/// Plays loops through the Mac's sound output, and starts again by itself if the output changes or stops.
@MainActor
final class LoopPlayer {
    /// Makes a running output. The last argument is called when the output has stopped and must be replaced.
    typealias MakeOutput = @MainActor (LoopRenderer, AVAudioFormat, @escaping @MainActor () -> Void) throws -> any SoundOutput

    /// Called when sound could not be brought back.
    var didFail: (String) -> Void = { _ in }

    private let makeOutput: MakeOutput
    private let log: SoundLog
    /// How often the sound going out is checked.
    private let interval: Duration
    private var output: (any SoundOutput)?
    private var renderer: LoopRenderer?
    private var sampleRate = 0.0
    private var monitor: Task<Void, Never>?
    private var recovery: Task<Void, Never>?

    init(log: SoundLog = .shared, interval: Duration = .seconds(1), makeOutput: @escaping MakeOutput = { try EngineOutput($0, format: $1, didStop: $2) }) {
        self.log = log
        self.interval = interval
        self.makeOutput = makeOutput
    }

    var position: TimeInterval? {
        renderer?.position.map { Double($0) / sampleRate }
    }

    func play(_ audio: LoopAudio, section: Int, sampleRate: Double) throws {
        if renderer == nil || self.sampleRate != sampleRate {
            tearDown()
            let renderer = LoopRenderer(sampleRate: sampleRate)
            self.sampleRate = sampleRate
            do { try start(renderer) } catch {
                log.problem("Playback could not start. \(error.localizedDescription) \(SoundLog.output)")
                throw error
            }
            self.renderer = renderer
            monitor = Task { [weak self, interval] in
                var watch = Watch()
                while true {
                    try? await Task.sleep(for: interval)
                    guard !Task.isCancelled, let self else { return }
                    self.check(&watch)
                }
            }
        }
        // While the output is being replaced, this is simply what will play next.
        renderer?.play(audio, section: section)
    }

    func stop() {
        guard let renderer else { return }
        log.note("Stopped.")
        renderer.play(nil, section: 0)
        let output = output
        self.output = nil
        tearDown()
        Task {
            // Let the fade finish, but never wait long if the device has gone away.
            for _ in 0..<20 where !renderer.isSilent { try? await Task.sleep(for: .milliseconds(10)) }
            output?.stop()
        }
    }

    private func start(_ renderer: LoopRenderer) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw CocoaError(.featureUnsupported)
        }
        output = try makeOutput(renderer, format) { [weak self] in self?.recover(because: "The sound output changed.") }
        log.note("Playing at \(Int(sampleRate)) Hz. \(SoundLog.output)")
    }

    private func tearDown() {
        monitor?.cancel()
        monitor = nil
        recovery?.cancel()
        recovery = nil
        output?.stop()
        output = nil
        renderer = nil
    }

    // MARK: Keeping it going

    private struct Watch {
        var stalled = 0
        var silent = 0
    }

    /// Notices when nothing is being asked for, and writes down when what goes out is silent.
    private func check(_ watch: inout Watch) {
        guard let renderer, recovery == nil else { return watch = Watch() }
        let sent = renderer.takeSent()
        guard sent.frames > 0 else {
            watch.stalled += 1
            if watch.stalled == 2 {
                watch = Watch()
                recover(because: "The sound output stopped asking for sound.")
            }
            return
        }
        watch.stalled = 0
        if sent.peak < 0.0005 {
            watch.silent += 1
            if watch.silent == 3 { log.note("What is playing here is silent (\(SoundLog.decibels(sent.peak))). The output itself is running.") }
        } else {
            if watch.silent >= 3 { log.note("Sound again (\(SoundLog.decibels(sent.peak))).") }
            watch.silent = 0
        }
    }

    /// Replaces the output. The renderer stays, so the loop carries on from where it was.
    private func recover(because reason: String) {
        guard recovery == nil, let renderer else { return }
        log.note("\(reason) Starting again.")
        output?.stop()
        output = nil
        recovery = Task { [weak self, interval] in
            var failure = ""
            // A device that has just been plugged in can need a few seconds.
            for attempt in 1...6 {
                guard !Task.isCancelled, let self else { return }
                do {
                    try self.start(renderer)
                    self.recovery = nil
                    return
                } catch {
                    failure = error.localizedDescription
                    self.log.problem("Attempt \(attempt) to start again failed. \(failure) \(SoundLog.output)")
                }
                try? await Task.sleep(for: interval)
            }
            guard !Task.isCancelled, let self else { return }
            self.recovery = nil
            self.tearDown()
            self.didFail(failure)
        }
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

/// The Mac's current sound output.
@MainActor
private final class EngineOutput: SoundOutput {
    private let engine = AVAudioEngine()
    private var observer: (any NSObjectProtocol)?

    init(_ renderer: LoopRenderer, format: AVAudioFormat, didStop: @escaping @MainActor () -> Void) throws {
        let node = LoopPlayer.sourceNode(renderer, format: format)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try engine.start()
        // The engine stops itself when the sound output changes.
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { _ in
            MainActor.assumeIsolated { didStop() }
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.stop()
    }
}
