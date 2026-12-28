import Foundation
import Observation

/// Finds the sounds in recordings, one recording at a time, in the background.
@MainActor
@Observable
final class SoundFinder {
    enum Status: Equatable {
        case waiting
        case working(Double)
        case ready(SongSounds)
        case failed(String)
    }

    private(set) var statuses: [Recording.ID: Status] = [:]
    @ObservationIgnored private var queue: [Recording] = []
    @ObservationIgnored private var work: Task<Void, Never>?

    /// Looks for sounds that were found earlier.
    func open(_ recording: Recording?) {
        guard let recording, statuses[recording.id] == nil,
            let found = SongSounds.load(for: recording.url)
        else { return }
        statuses[recording.id] = .ready(found)
    }

    func find(in recording: Recording) {
        switch statuses[recording.id] {
        case .waiting, .working: return
        default: break
        }
        statuses[recording.id] = .waiting
        queue.append(recording)
        guard work == nil else { return }
        work = Task { [weak self] in
            guard let self else { return }
            while !queue.isEmpty {
                let next = queue.removeFirst()
                statuses[next.id] = .working(0)
                let result = await Self.run(next.url) { [weak self] amount in
                    Task { @MainActor [weak self] in
                        if case .working = self?.statuses[next.id] { self?.statuses[next.id] = .working(amount) }
                    }
                }
                switch result {
                case .success(let sounds): statuses[next.id] = .ready(sounds)
                case .failure(let error): statuses[next.id] = .failed(error.localizedDescription)
                }
            }
            work = nil
        }
    }

    private nonisolated static func run(
        _ url: URL, progress: @escaping @Sendable (Double) -> Void
    ) async -> Result<SongSounds, any Error> {
        await Task.detached(priority: .userInitiated) {
            Result { try SongSeparator.run(url, progress: progress) }
        }.value
    }
}
