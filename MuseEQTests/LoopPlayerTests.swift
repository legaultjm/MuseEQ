import AVFoundation
import Testing

@testable import MuseEQ

/// Stands in for the Mac's sound output, which can then be made to fail.
@MainActor private final class FakeOutputs {
    final class Output: SoundOutput {
        let didStop: @MainActor () -> Void
        var isRunning = true
        private var pull: Task<Void, Never>?
        init(_ renderer: LoopRenderer, asks: Bool, didStop: @escaping @MainActor () -> Void) {
            self.didStop = didStop
            guard asks else { return }
            pull = Task {
                while !Task.isCancelled {
                    var samples = [Float](repeating: 0, count: 64)
                    samples.withUnsafeMutableBufferPointer { renderer.render(frames: 64, into: [$0.baseAddress!]) }
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
        }
        func stop() {
            isRunning = false
            pull?.cancel()
        }
    }
    var made: [Output] = []
    var failures = 0
    var asks = true
    var tries = 0

    func make(_ renderer: LoopRenderer, _: AVAudioFormat, didStop: @escaping @MainActor () -> Void) throws -> any SoundOutput {
        tries += 1
        if failures > 0 { failures -= 1; throw CocoaError(.featureUnsupported) }
        made.append(Output(renderer, asks: asks, didStop: didStop))
        return made.last!
    }
}

@MainActor
struct LoopPlayerTests {
    private let log = SoundLog(file: .temporaryDirectory.appending(path: "\(UUID().uuidString)/Sound.log"))
    private let outputs = FakeOutputs()
    private let audio = LoopAudio(channels: [[Float](repeating: 0.5, count: 1_000_000)])
    private var text: String { log.finish(); return (try? String(contentsOf: log.file, encoding: .utf8)) ?? "" }
    private func player() -> LoopPlayer { LoopPlayer(log: log, interval: .milliseconds(100), makeOutput: outputs.make) }
    private func wait(_ done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func comesBackAfterFailedAttemptsAndKeepsItsPlace() async throws {
        let player = player()
        try player.play(audio, section: 1, sampleRate: 48_000)
        await wait { (player.position ?? 0) > 0.01 }
        let place = try #require(player.position)
        outputs.failures = 2
        outputs.made[0].didStop()
        #expect(!outputs.made[0].isRunning)
        // Changing the EQ meanwhile must not start a second output.
        try player.play(audio, section: 1, sampleRate: 48_000)
        await wait { outputs.made.count == 2 }
        #expect(outputs.tries == 4 && outputs.made[1].isRunning && player.position ?? 0 >= place)
        #expect(text.contains("PROBLEM: Attempt 2"))
        player.stop()
    }

    @Test func replacesAnOutputThatStopsAsking() async throws {
        let player = player()
        outputs.asks = false
        try player.play(audio, section: 1, sampleRate: 48_000)
        outputs.asks = true
        await wait { outputs.made.count == 2 }
        #expect(outputs.made.count == 2 && text.contains("stopped asking for sound"))
        player.stop()
    }

    @Test func saysSoWhenSoundCannotComeBack() async throws {
        let player = player()
        var reason: String?
        player.didFail = { reason = $0 }
        try player.play(audio, section: 1, sampleRate: 48_000)
        outputs.failures = 100
        outputs.made[0].didStop()
        await wait { reason != nil }
        #expect(reason != nil && player.position == nil && outputs.tries == 7)
    }

    @Test func stoppingEndsTheAttempts() async throws {
        let player = player()
        try player.play(audio, section: 1, sampleRate: 48_000)
        outputs.failures = 100
        outputs.made[0].didStop()
        await wait { outputs.tries == 2 }
        player.stop()
        try await Task.sleep(for: .milliseconds(300))
        #expect(outputs.tries == 2)
    }

    @Test func writesDownThatTheSoundItselfIsSilent() async throws {
        let player = player()
        try player.play(LoopAudio(channels: [[Float](repeating: 0.0001, count: 48_000)]), section: 1, sampleRate: 48_000)
        await wait { text.contains("is silent") }
        #expect(text.contains("What is playing here is silent (-80 dB)") && outputs.made.count == 1)
        player.stop()
    }

    @Test func separationTracesCountAsSilence() {
        let song = [(0..<96_000).map { Float(0.2 * sin(Double($0) * 0.05)) }]
        let source = LoopSource(channels: song, sampleRate: 48_000)
        #expect(StemPicture(song.map { $0.map { $0 * 0.003 } }, of: nil, in: source) == nil)
        #expect(StemPicture(song.map { $0.map { $0 * 0.05 } }, of: nil, in: source) != nil)
    }
}
